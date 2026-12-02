import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/localization/app_localizations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    ChineseUtils.initializeFromDictionaryData([
      '',
      '',
      '',
      '複\t复\n製\t制\n貼\t贴\n選\t选\n彈\t弹\n單\t单\n閉\t闭\n關\t关\n'
          '對\t对\n話\t话\n塊\t块\n掃\t扫\n刪\t删\n啟\t启\n導\t导\n覽\t览\n'
          '顯\t显\n示\t示\n清\t清\n除\t除\n遮\t遮\n罩\t罩\n底\t底\n部\t部\n'
          '面\t面\n板\t板\n',
    ]);
  });

  setUp(UiLanguageText.clearCache);

  test('系統元件的選取字用繁體中文', () {
    const material = AppMaterialLocalizations();
    expect(material.cutButtonLabel, '剪下');
    expect(material.copyButtonLabel, '複製');
    expect(material.pasteButtonLabel, '貼上');
    expect(material.selectAllButtonLabel, '全選');
    expect(material.backButtonTooltip, '返回');
    expect(material.moreButtonTooltip, '更多');
    expect(material.scrimLabel, '遮罩');
    expect(material.popupMenuLabel, '彈出選單');
    expect(material.bottomSheetLabel, '底部面板');
    expect(material.clearButtonTooltip, '清除');

    const cupertino = AppCupertinoLocalizations();
    expect(cupertino.cutButtonLabel, '剪下');
    expect(cupertino.copyButtonLabel, '複製');
    expect(cupertino.pasteButtonLabel, '貼上');
    expect(cupertino.selectAllButtonLabel, '全選');
  });

  test('簡體旗標讓系統元件的字照 UiLanguageText 轉', () {
    final material = AppMaterialLocalizations(simplified: true);
    expect(material.cutButtonLabel, UiLanguageText.toSimplified('剪下'));
    expect(material.copyButtonLabel, UiLanguageText.toSimplified('複製'));
    expect(material.pasteButtonLabel, UiLanguageText.toSimplified('貼上'));
    expect(material.selectAllButtonLabel, UiLanguageText.toSimplified('全選'));
    expect(material.scrimLabel, UiLanguageText.toSimplified('遮罩'));

    final cupertino = AppCupertinoLocalizations(simplified: true);
    expect(cupertino.copyButtonLabel, UiLanguageText.toSimplified('複製'));
    expect(cupertino.selectAllButtonLabel, UiLanguageText.toSimplified('全選'));
  });

  testWidgets('介面切換繁簡時輸入框工具列跟著換，語系維持 en_US', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.hasStrings'
          ? <String, dynamic>{'value': true}
          : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    final controller = TextEditingController(text: '夜讀測試文字');
    addTearDown(controller.dispose);
    var locale = const Locale('zh', 'TW');

    Widget app() => MaterialApp(
      locale: locale,
      localizationsDelegates: const [
        AppMaterialLocalizations.delegate,
        AppCupertinoLocalizations.delegate,
      ],
      builder: (context, child) => UiLanguageScope(
        locale: locale,
        child: ChineseDisplayScope(child: AppLocalizationsScope(child: child!)),
      ),
      home: Scaffold(
        body: Column(
          children: [
            const Text('骨直關'),
            TextField(controller: controller, autofocus: true),
          ],
        ),
      ),
    );

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    Locale localeOfText() =>
        Localizations.localeOf(tester.element(find.text('骨直關')));
    Locale? paragraphLocale() => tester
        .renderObject<RenderParagraph>(find.byType(RichText).first)
        .locale;

    expect(localeOfText(), const Locale('en', 'US'));
    expect(paragraphLocale(), const Locale('en', 'US'));

    await tester.longPressAt(
      tester.getRect(find.byType(TextField)).centerLeft + const Offset(24, 0),
    );
    await tester.pumpAndSettle();

    expect(find.text('剪下'), findsOneWidget);
    expect(find.text('複製'), findsOneWidget);
    expect(find.text('貼上'), findsOneWidget);
    expect(find.text('全選'), findsOneWidget);

    locale = const Locale('zh', 'CN');
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    final simplified = {
      'cut': UiLanguageText.toSimplified('剪下'),
      'copy': UiLanguageText.toSimplified('複製'),
      'paste': UiLanguageText.toSimplified('貼上'),
      'selectAll': UiLanguageText.toSimplified('全選'),
    };
    expect(simplified['copy'], isNot('複製'));
    expect(find.text(simplified['cut']!), findsOneWidget);
    expect(find.text(simplified['copy']!), findsOneWidget);
    expect(find.text(simplified['paste']!), findsOneWidget);
    expect(find.text(simplified['selectAll']!), findsOneWidget);
    expect(localeOfText(), const Locale('en', 'US'));
    expect(paragraphLocale(), const Locale('en', 'US'));

    locale = const Locale('zh', 'TW');
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text('複製'), findsOneWidget);
    expect(find.text('全選'), findsOneWidget);
  });
}
