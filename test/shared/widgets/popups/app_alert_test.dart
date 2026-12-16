import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/text/clause_text.dart';

Future<void> _open(
  WidgetTester tester,
  void Function(BuildContext context) open, {
  Brightness brightness = Brightness.light,
  double textScale = 1,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(AppStyle.kraft, brightness),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => open(context),
            child: const Text('開'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('開'));
  await tester.pumpAndSettle();
}

/// 提示框裡每一段字的字級（圖示也是一段字）。
Set<double> _fontSizes(WidgetTester tester) {
  final sizes = <double>{};
  for (final element
      in find
          .descendant(
            of: find.byType(AppAlert<bool>),
            matching: find.byWidgetPredicate((w) => w is RichText),
          )
          .evaluate()) {
    final paragraph = element.renderObject! as RenderParagraph;
    final text = paragraph.text;
    void visit(InlineSpan span, double? inherited) {
      final size = span.style?.fontSize ?? inherited;
      if (span is TextSpan) {
        if ((span.text ?? '').trim().isNotEmpty) sizes.add(size!);
        for (final child in span.children ?? const <InlineSpan>[]) {
          visit(child, size);
        }
      }
    }

    visit(text, null);
  }
  return sizes;
}

void main() {
  testWidgets('提示框、數字輸入與更新用的對話框、選單共用淡入時間', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('開'))));
    final context = tester.element(find.text('開'));
    for (final show in <VoidCallback>[
      () => showAppAlert<void>(
        context: context,
        title: '標題',
        actions: const [AppAlertAction(label: '返回', value: null)],
      ),
      () => showAppDialog<void>(
        context: context,
        builder: (_) => const Dialog(child: Text('標題')),
      ),
      () => showGlassMenu<String>(
        context: context,
        anchor: const Rect.fromLTWH(40, 70, 44, 44),
        entries: const [GlassMenuItem(label: '標題', value: 'test')],
      ),
    ]) {
      show();
      await tester.pumpAndSettle();
      final route = ModalRoute.of(tester.element(find.text('標題')))!;
      expect(route.transitionDuration, AppMotion.menu);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('提示框只有兩種字級：標題與按鈕 17，其餘 15', (tester) async {
    await _open(
      tester,
      (context) => showAppConfirm(
        context: context,
        title: '刪除 3 本書？',
        message: '下載的章節與封面一起刪除。',
        irreversible: true,
        content: AlertTextField(
          controller: TextEditingController(),
          errorText: '請輸入名稱',
        ),
        confirmLabel: '刪除',
      ),
    );
    expect(_fontSizes(tester), {17.0, 15.0});
    expect(find.text('無法復原'), findsOneWidget);
  });

  testWidgets('兩顆按鈕同色同粗：左取消、右動作，刪除也不換色', (tester) async {
    for (final brightness in Brightness.values) {
      await _open(
        tester,
        (context) => showAppConfirm(
          context: context,
          title: '刪除 3 本書？',
          irreversible: true,
          confirmLabel: '刪除',
        ),
        brightness: brightness,
      );
      final cancel = tester.widget<Text>(find.text('取消'));
      final delete = tester.widget<Text>(find.text('刪除'));
      final primary = Theme.of(tester.element(find.text('刪除')))
          .colorScheme
          .primary;
      for (final label in [cancel, delete]) {
        expect(label.style!.color, primary);
        expect(label.style!.fontWeight, FontWeight.w600);
        expect(label.style!.fontSize, 17);
      }
      final left = tester.getCenter(find.text('取消'));
      final right = tester.getCenter(find.text('刪除'));
      expect(left.dy, right.dy);
      expect(left.dx, lessThan(right.dx));
      Navigator.of(tester.element(find.text('刪除'))).pop();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('三顆按鈕也橫排', (tester) async {
    await _open(
      tester,
      (context) => showAppAlert<String>(
        context: context,
        title: '書源',
        actions: const [
          AppAlertAction(label: '詳情', value: 'detail'),
          AppAlertAction(label: '除錯', value: 'debug'),
          AppAlertAction(label: '關閉', value: 'close'),
        ],
      ),
    );
    final ys = {
      for (final label in ['詳情', '除錯', '關閉'])
        tester.getCenter(find.text(label)).dy,
    };
    expect(ys, hasLength(1));
  });

  testWidgets('鍵盤擠掉高度時上下排的按鈕跟說明一起捲，不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    tester.view.padding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    bool? result;
    await _open(
      tester,
      (context) => showStatefulAppAlert<void>(
        context: context,
        fieldTexts: const [''],
        builder: (context, _, fields) => AppAlert<bool>(
          title: '指定下載範圍',
          content: AlertTextField(controller: fields.single),
          actions: const [
            AppAlertAction(label: '取消', value: false),
            AppAlertAction(label: '加入佇列', value: true),
          ],
          onAction: (value) {
            result = value;
            Navigator.of(context).pop();
          },
        ),
      ),
      textScale: 2,
    );
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.text('加入佇列'),
      40,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('加入佇列'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('窄畫面放大字級時按鈕改上下排，字不截斷、照樣按得到', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    bool? result;
    await _open(
      tester,
      (context) async => result = await showAppConfirm(
        context: context,
        title: 'AI 修復「書源」',
        message: '還沒設定 AI 服務。',
        confirmLabel: '設定 AI 服務',
      ),
      textScale: 1.6,
    );
    final cancel = tester.getRect(find.text('取消'));
    final configure = tester.getRect(find.text('設定 AI 服務'));
    expect(configure.top, greaterThan(cancel.bottom));
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.text('設定 AI 服務'),
        matching: find.byType(RichText),
      ),
    );
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(paragraph.size.height, lessThan(17 * 1.6 * 1.2 * 2));
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('設定 AI 服務'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('單行輸入框按鍵盤完成鍵就是送出；多行框的完成鍵是換行', (tester) async {
    final submitted = <String>[];
    await _open(
      tester,
      (context) => showStatefulAppAlert<void>(
        context: context,
        fieldTexts: const ['', ''],
        builder: (context, _, fields) => AppAlert<bool>(
          title: '輸入',
          content: Column(
            children: [
              AlertTextField(
                controller: fields[0],
                onSubmitted: (text) => submitted.add('單行:$text'),
              ),
              AlertTextField(controller: fields[1], maxLines: 5),
            ],
          ),
          actions: const [AppAlertAction(label: '確定', value: true)],
        ),
      ),
    );

    await tester.enterText(find.byType(TextField).first, '甲');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(submitted, ['單行:甲']);

    final multi = tester.widget<TextField>(find.byType(TextField).last);
    expect(multi.onSubmitted, isNull);
    expect(multi.maxLines, 5);
  });

  testWidgets('不是無法復原的提示不畫那一行', (tester) async {
    await _open(
      tester,
      (context) => showAppConfirm(
        context: context,
        title: '清除網頁資料？',
        message: '要登入的書源得重新驗證。',
      ),
    );
    expect(find.text('無法復原'), findsNothing);
  });

  testWidgets('說明是正常濃度的字色', (tester) async {
    for (final brightness in Brightness.values) {
      await _open(
        tester,
        (context) => showAppConfirm(
          context: context,
          title: '清除日誌？',
          message: '清除後就沒有了。',
        ),
        brightness: brightness,
      );
      final message = tester.widget<Text>(find.text('清除後就沒有了。'));
      final scheme = Theme.of(tester.element(find.text('清除後就沒有了。')))
          .colorScheme;
      expect(message.style!.color, scheme.onSurface);
      Navigator.of(tester.element(find.text('清除後就沒有了。'))).pop();
      await tester.pumpAndSettle();
    }
  });

  group('說明照子句換行', () {
    // 測試字型每個字都是一個字級寬：寬 10 個字。
    const style = TextStyle(fontSize: 10);
    String wrap(String text) => ClauseText.wrapClauses(
      text,
      TextPainter(textDirection: TextDirection.ltr),
      style,
      100,
    );

    test('斷點前八個字內有逗號時，在逗號後斷', () {
      expect(wrap('甲乙丙丁戊，己庚辛壬癸子丑寅'), '甲乙丙丁戊，\n己庚辛壬癸子丑寅');
    });

    test('標點後面的收引號跟著上一行', () {
      expect(wrap('甲乙「丙丁。」戊己庚辛壬癸子'), '甲乙「丙丁。」\n戊己庚辛壬癸子');
    });

    test('沒有標點、最後只剩一兩個字時，往前多帶兩個字', () {
      expect(wrap('甲乙丙丁戊己庚辛壬癸子'), '甲乙丙丁戊己庚辛\n壬癸子');
    });

    test('最後一行前面是表情符號時不往前帶，不會切壞', () {
      // 寬 6 個字：第一行排到「戊」，只剩「己」。「😀」是兩個 UTF-16
      // 單位，往前帶兩個單位會切在它中間。
      final wrapped = ClauseText.wrapClauses(
        '甲乙丙丁😀戊己',
        TextPainter(textDirection: TextDirection.ltr),
        style,
        60,
      );
      expect(wrapped.replaceAll('\n', ''), '甲乙丙丁😀戊己');
      for (final line in wrapped.split('\n')) {
        final last = line.codeUnitAt(line.length - 1);
        expect(last >= 0xD800 && last <= 0xDBFF, isFalse, reason: '行尾是半個字');
      }
    });

    test('一行排得下就不動，原本的換行照留', () {
      expect(wrap('甲乙丙'), '甲乙丙');
      expect(wrap('甲乙\n丙丁'), '甲乙\n丙丁');
    });
  });
}
