import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';

void main() {
  Widget page(GlassNavHeader header, {bool disableAnimations = false}) {
    return MaterialApp(
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(400, 800),
          padding: const EdgeInsets.only(top: 24),
          disableAnimations: disableAnimations,
        ),
        child: Scaffold(
          extendBodyBehindAppBar: true,
          appBar: header,
          body: const SizedBox.expand(),
        ),
      ),
    );
  }

  testWidgets('the title stays a single centred title', (tester) async {
    await tester.pumpWidget(page(const GlassNavHeader(title: '書架')));

    expect(find.text('書架'), findsOneWidget);
    expect(
      tester.getCenter(find.text('書架')).dx,
      closeTo(tester.getCenter(find.byType(GlassNavHeader)).dx, 0.5),
    );
  });

  testWidgets('字放大後標題放不下時整句縮小，縮到一般字級還放不下才可拖，不碰兩側的鈕', (tester) async {
    Future<Rect> pump(String title, double width, double scale) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: MediaQuery(
            data: MediaQueryData(
              size: Size(width, 640),
              textScaler: TextScaler.linear(scale),
            ),
            child: Scaffold(
              body: Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  width: width,
                  child: GlassNavHeader(
                    title: title,
                    leading: GlassIconButton(
                      icon: Icons.arrow_back,
                      onPressed: () {},
                    ),
                    actions: [
                      GlassIconButton(icon: Icons.more_horiz, onPressed: () {}),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      return tester.getRect(find.byType(NavHeaderTitle));
    }

    // 兩倍字級、寬 320：六個字縮小後整句看得到，和右邊的鈕留著間隔。
    const queue = '背景下載佇列';
    final header = await pump(queue, 320, 2);
    final shown = tester.getRect(find.text(queue));
    final button = tester.getRect(find.byType(GlassIconButton).last);
    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(shown.right, lessThanOrEqualTo(button.left - AppSpacing.md));
    expect(shown.width, lessThanOrEqualTo(header.width + 0.01));
    expect(shown.height, greaterThan(18), reason: '不小於一般字級');
    expect(shown.center.dy, closeTo(button.center.dy, 0.5));

    // 縮到一般字級還放不下的長書名照舊可拖、不縮小。
    const book = '關於長安城外那一夜大雨的漫長紀事';
    await pump(book, 320, 2);
    expect(find.byType(SingleChildScrollView), findsOneWidget);

    // 一般字級不縮，放不下照舊可拖。
    await pump(book, 320, 1);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(NavHeaderTitle),
        matching: find.byType(FittedBox),
      ),
      findsNothing,
    );
  });

  testWidgets('a header with nothing in its toolbar keeps only the status '
      'bar and the fade', (tester) async {
    await tester.pumpWidget(
      page(const GlassNavHeader(automaticallyImplyLeading: false)),
    );

    expect(
      tester.getSize(find.byType(GlassNavHeader)).height,
      24 + AppGlass.headerFadeHeight,
    );
  });

  testWidgets('the buttons sit as far below the status bar text as above the '
      'first content on a tall status bar', (tester) async {
    // Pixel 9：狀態列 54，字的下緣在 54 / 2 + 5 = 32。
    AppGlass.statusBarSlack = AppGlass.statusBarSlackOf(54);
    addTearDown(() => AppGlass.statusBarSlack = 0);
    late double contentTop;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(400, 800),
            padding: EdgeInsets.only(top: 54),
          ),
          child: Scaffold(
            extendBodyBehindAppBar: true,
            appBar: GlassNavHeader(
              title: '書架',
              leading: GlassIconButton(icon: Icons.sort, onPressed: () {}),
            ),
            body: Builder(
              builder: (context) {
                contentTop = MediaQuery.paddingOf(context).top;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      ),
    );

    final button = tester.getRect(find.byType(GlassIconButton));
    expect(button.top - 32, AppGlass.headerGap);
    expect(contentTop - button.bottom, AppGlass.headerGap);
  });

  testWidgets('頁首換按鈕時，正要淡出的是原本那顆，不重建一顆', (tester) async {
    GlassNavHeader header(String label) => GlassNavHeader(
      title: '書源管理',
      morph: true,
      automaticallyImplyLeading: false,
      leading: GlassTextButton(label: label, onPressed: () {}),
    );
    Element button(String label) =>
        tester.element(find.widgetWithText(GlassTextButton, label));
    await tester.pumpWidget(page(header('全選')));
    await tester.pumpAndSettle();
    final old = button('全選');
    await tester.pumpWidget(page(header('取消全選')));
    expect(button('全選'), same(old));
    await tester.pumpAndSettle();
    expect(find.text('全選'), findsNothing);
  });

  testWidgets('頁首的按鈕淡換到一半又連著換回來，每一格都正常，最後只剩要的那顆', (tester) async {
    GlassNavHeader header(String label) => GlassNavHeader(
      title: '書源管理',
      morph: true,
      automaticallyImplyLeading: false,
      leading: GlassTextButton(label: label, onPressed: () {}),
    );
    await tester.pumpWidget(page(header('全選')));
    await tester.pumpAndSettle();
    for (final label in ['取消全選', '全選', '取消全選', '全選']) {
      await tester.pumpWidget(page(header(label)));
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpAndSettle();
    expect(find.text('全選'), findsOneWidget);
    expect(find.text('取消全選'), findsNothing);
  });

  testWidgets('手指按著頁首的按鈕時換成別顆：放開不會按到換掉的那顆，再按是新的', (tester) async {
    final pressed = <String>[];
    GlassNavHeader header(String label) => GlassNavHeader(
      title: '書源管理',
      morph: true,
      automaticallyImplyLeading: false,
      leading: GlassTextButton(
        label: label,
        onPressed: () => pressed.add(label),
      ),
    );
    await tester.pumpWidget(page(header('全選')));
    await tester.pumpAndSettle();
    final at = tester.getCenter(find.text('全選'));
    final finger = await tester.startGesture(at);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpWidget(page(header('取消全選')));
    await tester.pump(const Duration(milliseconds: 40));
    await finger.up();
    await tester.pump();
    expect(pressed, isEmpty);
    await tester.tapAt(at);
    await tester.pumpAndSettle();
    expect(pressed, ['取消全選']);
  });

  testWidgets('系統關閉動畫時，頁首的按鈕直接換成新的寬度', (tester) async {
    GlassNavHeader header(String? label) => GlassNavHeader(
      title: '書源管理',
      morph: true,
      automaticallyImplyLeading: false,
      leading: label == null
          ? null
          : GlassTextButton(label: label, onPressed: () {}),
    );
    Widget still(GlassNavHeader header) =>
        page(header, disableAnimations: true);
    Size leading() => tester.getSize(find.byType(GlassMorph).first);

    await tester.pumpWidget(still(header(null)));
    expect(leading(), Size.zero);
    await tester.pumpWidget(still(header('全選')));
    final short = leading();
    expect(short.height, 44);
    await tester.pumpWidget(still(header('取消全選')));
    expect(leading().width, greaterThan(short.width));
    await tester.pumpWidget(still(header(null)));
    expect(leading(), Size.zero);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('a morphing slot without a button grows its glass from a point', (
    tester,
  ) async {
    GlassNavHeader header({required bool withButton}) => GlassNavHeader(
      title: '書源管理',
      morph: true,
      automaticallyImplyLeading: false,
      leading: withButton
          ? GlassTextButton(label: '全選', onPressed: () {})
          : null,
    );
    Size leading() => tester.getSize(find.byType(GlassMorph).first);

    await tester.pumpWidget(page(header(withButton: false)));
    expect(leading(), Size.zero, reason: '沒有按鈕時玻璃縮成一個點');

    await tester.pumpWidget(page(header(withButton: true)));
    await tester.pump(AppMotion.fade ~/ 2);
    final midway = leading();
    expect(midway.width, greaterThan(0));
    expect(midway.height, greaterThan(0));

    await tester.pumpAndSettle();
    final full = leading();
    expect(midway.width, lessThan(full.width), reason: '玻璃從點長大，不是一幀冒出來');
    expect(full.height, 44, reason: '照按鈕自己的高度，不被工具列拉高');

    await tester.pumpWidget(page(header(withButton: false)));
    await tester.pumpAndSettle();
    expect(leading(), Size.zero);
  });

  testWidgets('多選的頁首：一行放得下時兩側寫字，搜尋框太窄時收成圖示', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    tester.view.devicePixelRatio = 1;
    for (final (width, scale, words) in [
      (412.0, 1.0, true),
      (360.0, 1.0, true),
      (360.0, 1.5, false),
      (320.0, 2.0, false),
    ]) {
      tester.view.physicalSize = Size(width, 800);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      for (final all in [false, true]) {
        final label = all ? '全不選' : '全選';
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(AppStyle.paper, Brightness.light),
            home: Builder(
              builder: (context) => Scaffold(
                appBar: GlassNavHeader.selecting(
                  context,
                  search: SearchField(controller: controller),
                  allSelected: all,
                  onSelectAll: () {},
                  onDone: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final reason = '寬 $width、字級 $scale、$label';
        for (final text in [label, '完成']) {
          expect(
            find.text(text),
            words ? findsOneWidget : findsNothing,
            reason: reason,
          );
          if (!words) expect(find.byTooltip(text), findsOneWidget);
        }
        // 寫字時搜尋框至少留四個字；收成圖示時兩側只佔圓鈕的寬。
        final field = tester.getSize(find.byType(SearchField)).width;
        if (words) {
          expect(
            field,
            greaterThanOrEqualTo(AppGlass.buttonSize * 2 + 15 * scale * 4),
            reason: reason,
          );
        } else {
          for (final button in [0, 1]) {
            expect(
              tester.getSize(find.byType(GlassMorph).at(button)).width,
              AppGlass.buttonSize,
              reason: reason,
            );
          }
        }
        expect(tester.takeException(), isNull, reason: reason);
      }
    }
  });

  testWidgets('多選頁首量按鈕多寬時照按鈕實際的字樣，不看頁面外層的預設字樣', (tester) async {
    // 頁面的 context 在 Material 之外：繼承到的是最外層的錯誤字樣，和按鈕上
    // 實際畫的字型、字距都不同。
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 800);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: DefaultTextStyle(
          style: const TextStyle(letterSpacing: 40),
          child: Builder(
            builder: (context) => Scaffold(
              appBar: GlassNavHeader.selecting(
                context,
                search: SearchField(controller: controller),
                allSelected: false,
                onSelectAll: () {},
                onDone: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('全選'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
  });

  testWidgets('量按鈕字寬：在 Material 外面照內文字樣，裡面照當下的預設字樣', (tester) async {
    late BuildContext outside;
    late BuildContext inside;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: DefaultTextStyle(
          style: const TextStyle(letterSpacing: 40),
          child: Builder(
            builder: (context) {
              outside = context;
              return Material(
                child: DefaultTextStyle.merge(
                  style: const TextStyle(letterSpacing: 10),
                  child: Builder(
                    builder: (context) {
                      inside = context;
                      return const Center(
                        child: Text('全不選', style: AppTextStyles.uiMd),
                      );
                    },
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    final drawn = tester.getSize(find.text('全不選')).width;
    double widthIn(BuildContext context) =>
        barLabelWidth(context, '全不選', AppTextStyles.uiMd);
    expect(widthIn(inside), moreOrLessEquals(drawn, epsilon: 0.5));
    // 三個字，每個字的字距從 10 回到內文的。
    final body = Theme.of(outside).textTheme.bodyMedium!.letterSpacing ?? 0;
    expect(
      widthIn(outside),
      moreOrLessEquals(drawn - 3 * (10 - body), epsilon: 0.5),
    );
  });

  testWidgets('the left button keeps its own height like the right one', (
    tester,
  ) async {
    await tester.pumpWidget(
      page(
        GlassNavHeader(
          title: '已選 2 項',
          leading: GlassTextButton(label: '全選', onPressed: () {}),
          actions: [GlassTextButton(label: '完成', onPressed: () {})],
        ),
      ),
    );

    final left = tester.getSize(find.byType(GlassTextButton).first);
    final right = tester.getSize(find.byType(GlassTextButton).last);
    expect(left, right, reason: '同樣兩個字的鈕，左右一樣大');
    expect(left.height, AppGlass.buttonSize, reason: '不被工具列拉高');
  });

  group('tap targets', () {
    Widget tall({required double statusBar, required GlassNavHeader header}) {
      return MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(400, 800),
            padding: EdgeInsets.only(top: statusBar),
          ),
          child: Scaffold(
            extendBodyBehindAppBar: true,
            appBar: header,
            body: const SizedBox.expand(),
          ),
        ),
      );
    }

    // Android 的狀態列視窗收走它那一條的觸控，頁首的鈕往上收進狀態列的那一段
    // （ADR 0075）點不到；鈕往下補同樣多，可點的高度才還是 44。
    testWidgets('buttons under a tall status bar reach as far below as the '
        'status bar covers', (tester) async {
      AppGlass.statusBarSlack = AppGlass.statusBarSlackOf(54);
      addTearDown(() => AppGlass.statusBarSlack = 0);
      var taps = 0;
      await tester.pumpWidget(
        tall(
          statusBar: 54,
          header: GlassNavHeader(
            title: '書源管理',
            leading: GlassIconButton(icon: Icons.sort, onPressed: () => taps++),
          ),
        ),
      );
      final button = tester.getRect(find.byType(GlassIconButton));
      // 圓鈕上緣 46、狀態列下緣 54：蓋住 8。
      expect(button.top, 46);

      await tester.tapAt(button.bottomCenter + const Offset(0, 6));
      expect(taps, 1);
      await tester.tapAt(button.bottomCenter + const Offset(0, 9));
      expect(taps, 1, reason: '只補被狀態列蓋住的那 8');
      expect(
        tester.getRect(find.byType(GlassIconButton)),
        button,
        reason: '看得到的圓鈕不動',
      );
    });

    testWidgets('a header that clears the status bar adds nothing', (
      tester,
    ) async {
      var taps = 0;
      await tester.pumpWidget(
        tall(
          statusBar: 24,
          header: GlassNavHeader(
            title: '書源管理',
            leading: GlassIconButton(icon: Icons.sort, onPressed: () => taps++),
          ),
        ),
      );
      final button = tester.getRect(find.byType(GlassIconButton));
      await tester.tapAt(button.bottomCenter + const Offset(0, 2));
      expect(taps, 0);
    });

    testWidgets('the row under the title reaches 44 tall around a 34 tall '
        'capsule row', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        tall(
          statusBar: 24,
          header: GlassNavHeader(
            title: '搜尋',
            bottomHeight: GlassCapsule.height,
            bottom: Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 16),
                child: GlassCapsule(label: '搜尋', onTap: () => taps++),
              ),
            ),
          ),
        ),
      );
      final capsule = tester.getRect(find.byType(GlassCapsule));
      expect(capsule.height, GlassCapsule.height, reason: '看得到的高度不動');

      await tester.tapAt(capsule.topCenter + const Offset(0, -4));
      await tester.tapAt(capsule.bottomCenter + const Offset(0, 4));
      expect(taps, 2);
      await tester.tapAt(capsule.topCenter + const Offset(0, -6));
      expect(taps, 2);
    });
  });
}
