import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/database/dao/search_keyword_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:night_reader/features/search/widgets/search_scope_sheet.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/tap_reach.dart';

/// 搜尋頁的一行頁首：返回、搜尋框（右端是小膠囊）、✦。
void main() {
  late AppDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final getIt = GetIt.instance;
    await getIt.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    getIt
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(BookDao(db))
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<SearchBookDao>(SearchBookDao(db))
      ..registerSingleton<SearchKeywordDao>(SearchKeywordDao(db))
      ..registerSingleton<AiFindDao>(AiFindDao(db));
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<void> pumpSearch(
    WidgetTester tester, {
    double width = 400,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SearchPage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder glassOf(IconData icon) => find.ancestor(
    of: find.byIcon(icon),
    matching: find.byType(GlassIconButton),
  );

  Finder capsule() => find.byWidgetPredicate(
    (w) => w is GlassCapsule && (w.tooltip ?? '').startsWith('搜尋的類別'),
  );

  /// 畫出來的膠囊（裡面的 [GlassCapsule] 在縮放前量，外面這塊玻璃才是看到的）。
  Rect capsuleRect(WidgetTester tester) => tester.getRect(
    find.descendant(
      of: find.byType(SearchField),
      matching: find.byType(GlassMorph),
    ),
  );

  SearchProvider providerOf(WidgetTester tester) => Provider.of<SearchProvider>(
    tester.element(find.byType(SearchField)),
    listen: false,
  );

  /// 可以打字的那一段多寬。
  double typingRoom(WidgetTester tester) =>
      tester.getRect(find.byType(EditableText)).width;

  testWidgets('頁首只有一行：左右圓鈕貼齊卡片邊，搜尋框和圓鈕一樣高、夾在中間', (tester) async {
    await pumpSearch(tester);
    final back = tester.getRect(glassOf(Icons.arrow_back_ios_new_rounded));
    final sparkle = tester.getRect(glassOf(Icons.auto_awesome_outlined));
    final field = tester.getRect(find.byType(SearchField));

    expect(back.size, const Size.square(AppGlass.buttonSize));
    expect(sparkle.size, back.size);
    expect(back.left, AppGrouped.margin);
    expect(400 - sparkle.right, AppGrouped.margin);
    expect(field.top, back.top);
    expect(field.height, back.height);
    expect(field.left - back.right, AppSpacing.md);
    expect(sparkle.left - field.right, AppSpacing.md);
    expect(
      tester.getSize(find.byType(GlassNavHeader)).height,
      AppGlass.headerBottomOf(0),
    );
  });

  testWidgets('小膠囊與清除鈕的點擊範圍都有 44，收成圖示時也是', (tester) async {
    await pumpSearch(tester);
    for (final text in ['夜', '一個長到放不下的書名一個長到放不下的書名']) {
      await tester.enterText(find.byType(TextField), text);
      await tester.pumpAndSettle();
      final pill = capsuleRect(tester);
      final target = find.descendant(
        of: find.byType(SearchField),
        matching: find.byType(GlassMorph),
      );
      expect(pill.height, GlassCapsule.height);
      // 上下各補到 44；右邊到框邊，收成圓的時左邊也補到 44。
      for (final point in [
        pill.center - const Offset(0, 21.5),
        pill.center + const Offset(0, 21.5),
        pill.centerRight + const Offset(4.5, 0),
        Offset(pill.right + 5 - 43.5, pill.center.dy),
      ]) {
        expect(tapReaches(tester, point, target), isTrue, reason: '$point');
      }
      final clear = find.byTooltip('清除');
      final cross = tester.getRect(clear);
      for (final point in [
        Offset(pill.left - 5.5, pill.center.dy),
        Offset(pill.left - 5 - 43.5, pill.center.dy),
        Offset(cross.center.dx, pill.center.dy - 21.5),
        Offset(cross.center.dx, pill.center.dy + 21.5),
      ]) {
        expect(tapReaches(tester, point, clear), isTrue, reason: '$point');
      }
    }
  });

  testWidgets('打字放不下時膠囊收成只剩圖示、讓出位置；收起鍵盤也不擠掉字，清空才回來', (tester) async {
    await pumpSearch(tester);
    final full = capsuleRect(tester);
    expect(find.text('小說').hitTestable(), findsOneWidget);

    await tester.enterText(find.byType(TextField), '夜');
    await tester.pumpAndSettle();
    expect(capsuleRect(tester), full);
    final before = typingRoom(tester);

    final label = tester.getTopRight(find.text('小說'));
    await tester.enterText(find.byType(TextField), '一個長到放不下的書名一個長到放不下的書名');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.getTopRight(find.text('小說')), label, reason: '字留在原地淡掉');
    await tester.pump(AppMotion.fade ~/ 2);
    final midway = capsuleRect(tester);
    expect(midway.width, inExclusiveRange(GlassCapsule.height, full.width));
    expect(midway.right, full.right, reason: '右邊不動，只往右收');
    await tester.pumpAndSettle();
    expect(capsuleRect(tester).width, GlassCapsule.height);
    expect(find.text('小說'), findsNothing);
    expect(typingRoom(tester), greaterThan(before));

    // 收成圖示時按下去、過幾格才放開，照樣打開選單，鍵盤收起。
    final press = await tester.startGesture(capsuleRect(tester).center);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    await press.up();
    await tester.pumpAndSettle();
    expect(find.text('精準搜尋'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.testTextInput.hasAnyClients, isFalse);
    expect(capsuleRect(tester).width, GlassCapsule.height);
    await tester.tap(find.byTooltip('清除'));
    await tester.pumpAndSettle();
    expect(capsuleRect(tester), full);
    expect(find.text('小說').hitTestable(), findsOneWidget);
  });

  testWidgets('送出搜尋後照字放不放得下：長書名讓出位置，短書名照樣寫類別', (tester) async {
    for (final width in [360.0, 393.0]) {
      final reason = '寬 $width';
      await pumpSearch(tester, width: width);
      final full = capsuleRect(tester);
      Future<void> submit(String text) async {
        await tester.enterText(find.byType(TextField), text);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(tester.testTextInput.hasAnyClients, isFalse, reason: reason);
      }

      await submit('夜雨');
      expect(capsuleRect(tester), full, reason: reason);
      expect(find.text('小說').hitTestable(), findsOneWidget, reason: reason);
      final before = typingRoom(tester);

      await submit('長安十二時辰之外的故事');
      expect(capsuleRect(tester).width, GlassCapsule.height, reason: reason);
      expect(find.text('小說'), findsNothing, reason: reason);
      expect(
        typingRoom(tester) - before,
        closeTo(full.width - GlassCapsule.height, 0.01),
        reason: '$reason：收起來的寬度全讓給字',
      );
      expect(typingRoom(tester), greaterThan(15 * 6), reason: reason);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });

  testWidgets('組字時字數忽長忽短，膠囊收起後不跟著伸縮；離開輸入且放得下、或清空才展開', (tester) async {
    await pumpSearch(tester, width: 360);
    final full = capsuleRect(tester);
    await tester.showKeyboard(find.byType(TextField));
    Future<void> compose(String done, String typing) async {
      final text = '$done$typing';
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
          composing: typing.isEmpty
              ? TextRange.empty
              : TextRange(start: done.length, end: text.length),
        ),
      );
      await tester.pump();
    }

    await compose('長安十二', 'ㄕˊ');
    await tester.pumpAndSettle();
    expect(capsuleRect(tester).width, GlassCapsule.height);
    for (final (done, typing) in [
      ('長安', ''),
      ('長安', 'ㄕˊ'),
      ('長安時', ''),
      ('長', ''),
      ('長', 'ㄢ'),
      ('長安十二', 'ㄔㄣˊ'),
      ('長安', ''),
    ]) {
      await compose(done, typing);
      for (var i = 0; i < 4; i++) {
        expect(
          capsuleRect(tester).width,
          GlassCapsule.height,
          reason: '$done｜$typing',
        );
        await tester.pump(AppMotion.fade ~/ 3);
      }
    }

    // 「長安」放得下：離開輸入就展開。
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pumpAndSettle();
    expect(capsuleRect(tester), full);

    // 收起後在輸入中清空，也展開。
    await tester.showKeyboard(find.byType(TextField));
    await compose('長安十二時辰', '');
    await tester.pumpAndSettle();
    expect(capsuleRect(tester).width, GlassCapsule.height);
    await compose('', '');
    await tester.pumpAndSettle();
    expect(capsuleRect(tester), full);
    expect(find.text('小說').hitTestable(), findsOneWidget);
  });

  testWidgets('選單由上而下是三個類別、搜尋範圍、精準搜尋；選了照舊生效，有篩選時膠囊換選中色', (tester) async {
    await tester.runAsync(
      () => GetIt.instance<BookSourceDao>().upsertAll([
        BookSource(
          bookSourceUrl: 'https://a.example',
          bookSourceName: '甲源',
          bookSourceGroup: '常用',
          searchUrl: '/s?q={{key}}',
        ),
        BookSource(
          bookSourceUrl: 'https://b.example',
          bookSourceName: '乙源',
          bookSourceType: 2,
          searchUrl: '/s?q={{key}}',
        ),
      ]),
    );
    await pumpSearch(tester);
    await tester.runAsync(() => providerOf(tester).ready);
    await tester.pumpAndSettle();
    GlassCapsule pill() => tester.widget<GlassCapsule>(capsule());
    expect(pill().selected, isFalse);

    Future<void> open() async {
      await tester.tap(capsule());
      await tester.pumpAndSettle();
    }

    await open();
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    final order = [
      top('小說源　1'),
      top('漫畫源　1'),
      top('有聲源　0'),
      top('搜尋範圍　全部'),
      top('精準搜尋'),
    ];
    expect(order, [...order]..sort());
    // 和其他頁首選單一樣在搜尋框下面隔一段，右緣切齊框邊。
    final menu = tester.getRect(
      find
          .ancestor(of: find.text('精準搜尋'), matching: find.byType(GlassSurface))
          .first,
    );
    final field = tester.getRect(find.byType(SearchField));
    expect(menu.top, moreOrLessEquals(field.bottom + AppSpacing.sm));
    expect(menu.right, moreOrLessEquals(field.right));
    // 沒有書源的那一類灰掉，點了不動。
    await tester.tap(find.text('有聲源　0'));
    await tester.pumpAndSettle();
    expect(providerOf(tester).kind, BookSourceKind.novel);

    await tester.tap(find.text('漫畫源　1'));
    await tester.pumpAndSettle();
    expect(providerOf(tester).kind, BookSourceKind.comic);
    expect(pill().label, '漫畫');
    expect(pill().selected, isFalse, reason: '類別寫在字上，不算篩選');

    await open();
    await tester.tap(find.text('精準搜尋'));
    await tester.pumpAndSettle();
    expect(providerOf(tester).precisionSearch, isTrue);
    expect(pill().selected, isTrue);

    await open();
    await tester.tap(find.text('精準搜尋'));
    await tester.pumpAndSettle();
    expect(pill().selected, isFalse);

    await open();
    await tester.tap(find.text('搜尋範圍　全部'));
    await tester.pumpAndSettle();
    expect(find.byType(SearchScopeSheet), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => providerOf(tester).updateSearchScope(SearchScope('常用')),
    );
    await tester.pumpAndSettle();
    expect(pill().selected, isTrue);
    await open();
    expect(find.text('搜尋範圍　常用'), findsOneWidget);
  });

  testWidgets('窄手機、字略放大時，還沒打字膠囊照樣寫著類別，提示字換短的', (tester) async {
    for (final width in [360.0, 412.0]) {
      for (final scale in [1.0, 1.15]) {
        final reason = '寬 $width、字級 $scale';
        await pumpSearch(tester, width: width, textScale: scale);
        expect(find.text('小說').hitTestable(), findsOneWidget, reason: reason);
        // 「搜尋書名或作者」或放不下時的「書名或作者」。
        final hint = find.descendant(
          of: find.byType(TextField),
          matching: find.textContaining('書名或作者'),
        );
        expect(
          tester.getRect(hint).right,
          lessThanOrEqualTo(capsuleRect(tester).left),
          reason: reason,
        );
        expect(tester.takeException(), isNull, reason: reason);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    }
  });

  testWidgets('各種寬度與字級：一行放得下，膠囊整顆在框裡，字看得到幾個', (tester) async {
    for (final width in [320.0, 360.0, 412.0]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        final reason = '寬 $width、字級 $scale';
        await pumpSearch(tester, width: width, textScale: scale);
        for (final text in ['', '夜雨', '一個長到放不下的書名一個長到放不下']) {
          await tester.enterText(find.byType(TextField), text);
          await tester.pumpAndSettle();
          final field = tester.getRect(find.byType(SearchField));
          final pill = capsuleRect(tester);
          expect(field.height, AppGlass.buttonSize, reason: reason);
          expect(pill.height, closeTo(GlassCapsule.height, 0.01));
          expect(pill.right, lessThan(field.right), reason: reason);
          expect(
            typingRoom(tester),
            greaterThanOrEqualTo(15 * scale * 2),
            reason: '$reason、「$text」',
          );
          expect(tester.takeException(), isNull, reason: reason);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    }
  });
}
