import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

import '../../../support/opener.dart';

void main() {
  /// 推入 [page]，停在進場的第一格。
  Future<void> open(WidgetTester tester, {required Widget page}) async {
    await pumpOpener(
      tester,
      (context) =>
          Navigator.of(context)
              .push(MaterialPageRoute<void>(builder: (_) => page)),
      label: '開啟',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開啟'));
    await tester.pump();
  }

  setUpAll(
    () =>
        ChineseUtils.initializeFromDictionaryData(['', '', '', '書\t书\n籤\t签\n']),
  );

  testWidgets('分隔線從文字起點縮排到另一端，顏色和粗細跟卡片一致', (tester) async {
    for (final direction in TextDirection.values) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Directionality(
            textDirection: direction,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 260),
                child: const InsetSeparator(indent: 32),
              ),
            ),
          ),
        ),
      );
      final line = find.byType(InsetSeparator);
      expect(tester.getSize(line), const Size(260, AppGlass.hairline));
      expect(
        line,
        paints..rect(
          rect: Rect.fromLTWH(
            direction == TextDirection.ltr ? 32 : 0,
            0,
            228,
            AppGlass.hairline,
          ),
          color: AppChrome.of(tester.element(line)).separator,
        ),
      );
    }
  });

  testWidgets('推入頁面的進場照組本身的設定畫組標題：書名不跟介面語言轉換', (tester) async {
    await tester.pumpWidget(
      UiLanguageScope(
        locale: const Locale('zh', 'CN'),
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => Scaffold(
                        body: GroupedListView(
                          children: [
                            GroupedSection(
                              children: [
                                GroupedRow(
                                  title: '書名',
                                  heading: true,
                                  translateTitle: false,
                                ),
                                GroupedRow(title: '書籤'),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  child: const Text('開啟'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();

    expect(find.text('书签'), findsOneWidget);
    expect(find.text('書名'), findsOneWidget);
    expect(find.text('书名'), findsNothing);
  });

  group('進場的三段', () {
    Widget list() => const GroupedListView(
      children: [
        GroupedSection(
          header: '外觀',
          children: [GroupedRow(title: '風格')],
        ),
      ],
    );

    testWidgets('不是在進場中掛上的清單第一格就是內容，沒有骨架', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Scaffold(body: list()),
        ),
      );
      expect(find.text('風格'), findsOneWidget);
      expect(find.byType(GroupedListSkeleton), findsNothing);
    });

    testWidgets('推入的頁面進場中只畫骨架、不建任何一列；進場播完才換成內容，之後骨架拿掉', (tester) async {
      await open(tester, page: Scaffold(body: list()));
      final route = ModalRoute.of(
        tester.element(find.byType(GroupedListView, skipOffstage: false)),
      )!;
      var frames = 0;
      while (!route.animation!.isCompleted) {
        expect(
          find.byType(GroupedListSkeleton, skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.text('風格', skipOffstage: false),
          findsNothing,
          reason: '進場第 $frames 格不建列',
        );
        await tester.pump(const Duration(milliseconds: 16));
        frames++;
      }
      expect(frames, greaterThan(5), reason: '進場要播一段');

      // 進場播完後才在骨架底下建好，換場途中骨架與內容都在。
      var overlapped = false;
      for (var i = 0; i < 120 && !overlapped; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        overlapped =
            find.text('風格').evaluate().isNotEmpty &&
            find.byType(GroupedListSkeleton).evaluate().isNotEmpty;
      }
      expect(overlapped, isTrue, reason: '照骨架換場換成內容');

      await tester.pumpAndSettle();
      expect(find.text('風格'), findsOneWidget);
      expect(find.byType(GroupedListSkeleton), findsNothing, reason: '換好就拿掉');
    });

    testWidgets('進場途中頁面重建、換了列的內容，不重算骨架的字；換上的是最新內容', (tester) async {
      final tick = ValueNotifier(0);
      addTearDown(tick.dispose);
      var measured = 0;
      await open(
        tester,
        page: ValueListenableBuilder(
          valueListenable: tick,
          builder: (_, value, _) => Scaffold(
            body: GroupedListView(
              children: [_Measured('第 $value 版', () => measured++)],
            ),
          ),
        ),
      );
      await tester.pump();
      final first = measured;
      expect(first, greaterThan(0));
      for (var i = 0; i < 60; i++) {
        if (i.isEven) tick.value++;
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      expect(measured, first);
      expect(find.text('第 ${tick.value} 版'), findsOneWidget);
    });
  });

  group('換場後先建畫面外的列', () {
    // 八組各五列，比一個畫面長、在畫面加下面三個畫面以內。
    const sections = 8;
    const rowsPerSection = 5;
    String title(int s, int r) => '第$s組第$r列';

    int builtRows() => find
        .textContaining('組第', skipOffstage: false, findRichText: true)
        .evaluate()
        .length;

    Widget page({List<Widget> extra = const []}) => Scaffold(
      body: GroupedListView(
        children: [
          for (var s = 0; s < sections; s++)
            GroupedSection(
              children: [
                for (var r = 0; r < rowsPerSection; r++)
                  GroupedRow(title: title(s, r)),
                if (s == 0) ...extra,
              ],
            ),
        ],
      ),
    );

    /// 推到換場播完：骨架拿掉的那一格。
    Future<void> reveal(WidgetTester tester) async {
      bool skeleton() => find
          .byType(GroupedListSkeleton, skipOffstage: false)
          .evaluate()
          .isNotEmpty;
      expect(skeleton(), isTrue, reason: '推入的頁面先畫骨架');
      for (var i = 0; i < 300 && skeleton(); i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(skeleton(), isFalse);
    }

    ScrollPosition position(WidgetTester tester) =>
        tester.state<ScrollableState>(find.byType(Scrollable).last).position;

    testWidgets('換場播完後一格最多建一列，捲軸長度不動；都建好後捲動不再建列、也不拆掉', (tester) async {
      await open(tester, page: page());
      await reveal(tester);
      var built = builtRows();
      expect(
        built,
        lessThan(sections * rowsPerSection),
        reason: '整組在畫面外的列換場不等它們',
      );
      final length = position(tester).maxScrollExtent;
      // 開頭可能先讓一格給還在排的畫面，之後一格一列、不停下來。
      final frames = sections * rowsPerSection - built + 2;
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(builtRows() - built, lessThanOrEqualTo(1), reason: '一格最多一列');
        built = builtRows();
        expect(position(tester).maxScrollExtent, length);
        expect(position(tester).pixels, 0);
      }
      expect(built, sections * rowsPerSection, reason: '逐格建完');
      await tester.pumpAndSettle();

      // 手指捲到底再捲回來，每一格都沒有新建或拆掉的列。
      final gesture = await tester.startGesture(const Offset(400, 500));
      for (var i = 0; i < 120; i++) {
        await gesture.moveBy(Offset(0, i < 60 ? -40 : 40));
        await tester.pump(const Duration(milliseconds: 16));
        expect(builtRows(), sections * rowsPerSection, reason: '捲動第 $i 格');
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(builtRows(), sections * rowsPerSection);
    });

    // Android 上任何無障礙服務讀過一次畫面，引擎就把 `accessibleNavigation` 開著
    // （AccessibilityBridge.java:804），不限讀屏：自動點擊、隨選朗讀的手機也是。
    group('讀屏與其他無障礙服務開著', () {
      final names = [
        for (var s = 0; s < sections; s++)
          for (var r = 0; r < rowsPerSection; r++) title(s, r),
      ];

      Set<String> readable() => {
        for (final name in names)
          if (find.semantics.byLabel(RegExp(name)).evaluate().isNotEmpty) name,
      };

      /// 照讀屏的方式一段一段往下捲到底，沿途拿得到的列。
      Future<Set<String>> readThrough(WidgetTester tester) async {
        final seen = readable();
        for (var i = 0; i < 20 && position(tester).extentAfter > 0; i++) {
          tester.semantics.scrollUp();
          for (var f = 0; f < 40; f++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          seen.addAll(readable());
        }
        expect(position(tester).extentAfter, 0);
        return seen;
      }

      Future<void> openWithServices(WidgetTester tester, Widget page) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(accessibleNavigation: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        await open(tester, page: page);
        await reveal(tester);
        expect(SemanticsBinding.instance.semanticsEnabled, isTrue);
        expect(
          MediaQuery.accessibleNavigationOf(
            tester.element(find.byType(GroupedListView)),
          ),
          isTrue,
        );
      }

      testWidgets('照樣一格最多建一列，建好的列讀屏馬上拿得到，最後每一列都在', (tester) async {
        final semantics = tester.ensureSemantics();
        await openWithServices(tester, page());
        var built = builtRows();
        expect(built, lessThan(names.length));
        final frames = names.length - built + 2;
        for (var i = 0; i < frames; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(builtRows() - built, lessThanOrEqualTo(1));
          built = builtRows();
          if (built < names.length) {
            expect(readable(), hasLength(built), reason: '第 $i 格');
          }
        }
        expect(built, names.length);
        await tester.pumpAndSettle();
        expect(await readThrough(tester), names.toSet());
        semantics.dispose();
      });

      testWidgets('畫面上的動畫停不下來，先建的一直輪不到：往下捲照樣拿得到每一列', (tester) async {
        final semantics = tester.ensureSemantics();
        await openWithServices(
          tester,
          page(
            extra: const [
              GroupedRow(title: '檢查中', trailing: LoadingSpinner(size: 22)),
            ],
          ),
        );
        for (var i = 0; i < 60; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(builtRows(), lessThan(names.length), reason: '還有沒建的列');
        expect(await readThrough(tester), names.toSet());
        semantics.dispose();
      });
    });

    Finder row(int index) => find.text(
      title(index ~/ rowsPerSection, index % rowsPerSection),
      findRichText: true,
      skipOffstage: false,
    );

    /// 這一列在畫面裡而且真的畫出來了。
    bool painted(WidgetTester tester, int index) {
      final element = row(index).evaluate().firstOrNull;
      if (element == null) return false;
      RenderObject child = element.renderObject!;
      if (!child.attached) return false;
      for (var up = child.parent; up != null; child = up, up = up.parent) {
        if (!up.paintsChild(child)) return false;
      }
      return tester
          .getRect(find.byType(ListView))
          .overlaps(tester.getRect(row(index)));
    }

    testWidgets('還沒建完就按住往下捲：讓路，露出來的列當場就有；放手停了再接著建', (tester) async {
      await open(tester, page: page());
      await reveal(tester);
      await tester.pump(const Duration(milliseconds: 16));
      final gesture = await tester.startGesture(const Offset(400, 500));
      await tester.pump(const Duration(milliseconds: 16));
      final held = builtRows();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(builtRows(), held, reason: '手指按著不建');

      var before = position(tester).pixels;
      for (var i = 0; i < 40; i++) {
        final rows = builtRows();
        await gesture.moveBy(const Offset(0, -30));
        await tester.pump(const Duration(milliseconds: 16));
        expect(builtRows() - rows, lessThanOrEqualTo(2), reason: '第 $i 格');
        final now = position(tester).pixels;
        expect(now - before, lessThanOrEqualTo(30.01), reason: '位置不跳');
        before = now;
        // 畫面裡沒有只佔位的列：看得到的列連著，一直排到畫面底。
        final shown = [
          for (var row = 0; row < sections * rowsPerSection; row++)
            if (painted(tester, row)) row,
        ];
        expect(shown, isNotEmpty);
        expect(shown.last - shown.first, shown.length - 1, reason: '中間缺列');
        if (shown.last < sections * rowsPerSection - 1) {
          final bottom = tester.getRect(find.byType(ListView)).bottom;
          expect(
            tester.getRect(row(shown.last)).bottom,
            greaterThan(bottom - 90),
            reason: '第 $i 格底下留白',
          );
        }
      }
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pump(AppMotion.stillGap);
      await tester.pumpAndSettle();
      expect(builtRows(), sections * rowsPerSection);
    });

    for (final gap in [8, 16, 33, 50]) {
      testWidgets('內容在骨架底下建時插進幾列，一顯示就捲：不留白（每格 $gap 毫秒）', (tester) async {
        final frame = Duration(milliseconds: gap);
        // 上面那一組排滿畫面，下面那一組整組在畫面外，換場播完才建。
        const above = 14;
        final rows = ValueNotifier([for (var i = 0; i < 50; i++) '第$i筆']);
        addTearDown(rows.dispose);
        await open(
          tester,
          page: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: rows,
              builder: (_, titles, _) => GroupedListView(
                children: [
                  for (final (key, part) in [
                    ('上', titles.take(above)),
                    ('下', titles.skip(above)),
                  ])
                    GroupedSection(
                      key: ValueKey(key),
                      sliced: true,
                      children: [
                        for (final title in part)
                          GroupedRow(key: ValueKey(title), title: title),
                      ],
                    ),
                ],
              ),
            ),
          ),
        );
        bool skeleton() => find
            .byType(GroupedListSkeleton, skipOffstage: false)
            .evaluate()
            .isNotEmpty;
        Finder row(String title) =>
            find.text(title, findRichText: true, skipOffstage: false);
        for (var i = 0; i < 300 && row('第0筆').evaluate().isEmpty; i++) {
          await tester.pump(frame);
        }
        expect(skeleton(), isTrue, reason: '骨架還在上面');
        // 照掛上的順序，插在下面那一組前頭的這幾列排在最後面。
        rows.value = [
          for (final (i, title) in rows.value.indexed) ...[
            title,
            if (i >= above && i < above + 4) '插進$i筆',
          ],
        ];
        for (var i = 0; i < 300 && skeleton(); i++) {
          await tester.pump(frame);
        }
        expect(skeleton(), isFalse);

        bool painted(String title) {
          final element = row(title).evaluate().firstOrNull;
          if (element == null) return false;
          RenderObject child = element.renderObject!;
          for (var up = child.parent; up != null; child = up, up = up.parent) {
            if (!up.paintsChild(child)) return false;
          }
          return true;
        }

        final view = tester.getRect(find.byType(ListView));
        final gesture = await tester.startGesture(view.center);
        for (var i = 0; i < 20; i++) {
          await gesture.moveBy(const Offset(0, -30));
          await tester.pump(frame);
          final shown = [
            for (final (at, title) in rows.value.indexed)
              if (painted(title) && tester.getRect(row(title)).overlaps(view))
                at,
          ];
          expect(shown, [
            for (var at = shown.first; at <= shown.last; at++) at,
          ], reason: '第 $i 格中間缺列');
          expect(
            tester.getRect(row(rows.value[shown.last])).bottom,
            greaterThan(view.bottom - 90),
            reason: '第 $i 格底下留白',
          );
        }
        await gesture.up();
        await tester.pumpAndSettle();
      });
    }

    testWidgets('還沒建完就跳到最下面：看著的列不動，上方的列照樣建完', (tester) async {
      await open(tester, page: page());
      await reveal(tester);
      position(tester).jumpTo(position(tester).maxScrollExtent);
      await tester.pump();
      final last = find.text(
        title(sections - 1, rowsPerSection - 1),
        findRichText: true,
      );
      expect(last.hitTestable(), findsOneWidget);
      final y = tester.getTopLeft(last).dy;
      for (var i = 0; i < 80; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.getTopLeft(last).dy, closeTo(y, 0.5), reason: '第 $i 格');
      }
      expect(builtRows(), sections * rowsPerSection);
    });

    testWidgets('建到一半離開頁面，不留計時器也不出錯', (tester) async {
      await open(tester, page: page());
      await reveal(tester);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('換場後清單高度變了（鍵盤升降），建好的列不拆掉重建', (tester) async {
      addTearDown(tester.view.reset);
      await open(tester, page: page());
      await reveal(tester);
      await tester.pumpAndSettle();
      final before = [
        for (var s = 0; s < 2; s++)
          for (var r = 0; r < rowsPerSection; r++)
            tester.element(
              find.text(title(s, r), skipOffstage: false, findRichText: true),
            ),
      ];
      tester.view.physicalSize = tester.view.physicalSize / 2;
      await tester.pump();
      tester.view.resetPhysicalSize();
      await tester.pump();
      final after = [
        for (var s = 0; s < 2; s++)
          for (var r = 0; r < rowsPerSection; r++)
            tester.element(
              find.text(title(s, r), skipOffstage: false, findRichText: true),
            ),
      ];
      for (final (i, element) in after.indexed) {
        expect(identical(element, before[i]), isTrue, reason: '第 $i 列被重建');
      }
    });

    testWidgets('換場後才多出來的列（打開開關多出的）直接建，不排隊', (tester) async {
      final extra = ValueNotifier<bool>(false);
      addTearDown(extra.dispose);
      await open(
        tester,
        page: ValueListenableBuilder<bool>(
          valueListenable: extra,
          builder: (context, shown, _) =>
              page(extra: [if (shown) const GroupedRow(title: '多出來的列')]),
        ),
      );
      await tester.pumpAndSettle();
      extra.value = true;
      await tester.pump();
      expect(find.text('多出來的列', findRichText: true), findsOneWidget);
    });
  });

  group('第一項的位置', () {
    Future<double> topUnder(
      WidgetTester tester, {
      PreferredSizeWidget? appBar,
      bool extend = true,
    }) async {
      late double top;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: MediaQuery(
            data: const MediaQueryData(padding: EdgeInsets.only(top: 32)),
            child: Scaffold(
              extendBodyBehindAppBar: extend,
              appBar: appBar,
              body: Builder(
                builder: (context) {
                  top = GroupedListView.topOf(context);
                  return const SizedBox();
                },
              ),
            ),
          ),
        ),
      );
      return top;
    }

    testWidgets('內容延伸到玻璃頁首底下：接在頁首的淡出下面', (tester) async {
      final top = await topUnder(
        tester,
        appBar: const GlassNavHeader(title: '標題'),
      );
      expect(
        top,
        32 + AppGlass.headerToolbarHeight + AppGlass.headerFadeHeight,
      );
    });

    testWidgets('一般頁首、沒延伸到頁首底下、沒有頁首：照系統留的內距，不會是負的', (tester) async {
      expect(
        await topUnder(tester, appBar: AppBar(title: const Text('標題'))),
        32 + kToolbarHeight,
      );
      expect(
        await topUnder(
          tester,
          appBar: const GlassNavHeader(title: '標題'),
          extend: false,
        ),
        0,
      );
      expect(await topUnder(tester), 32);
    });

    test('只有第一項是一組時換成上方間距 0，其他項照舊', () {
      const second = GroupedSection(children: []);
      final items = GroupedListView.itemsOf(const [
        GroupedSection(children: []),
        second,
      ]);
      expect((items[0] as GroupedSection).topGap, 0);
      expect(identical(items[1], second), isTrue);
      final padded = GroupedListView.itemsOf(const [
        Padding(padding: EdgeInsets.only(top: 4), child: SizedBox()),
      ]);
      expect(padded.single, isA<Padding>());
    });
  });
}

class _Measured extends StatelessWidget implements GroupedSkeletonItem {
  const _Measured(this.text, this.onMeasure);

  final String text;
  final VoidCallback onMeasure;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    onMeasure();
    return const GroupedItemShape(44);
  }

  @override
  Widget build(BuildContext context) => SizedBox(height: 44, child: Text(text));
}
