import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

/// 畫面中央放一顆寫著 [label] 的按鈕，按下去做 [onPressed]：打開面板、
/// 對話框，或推進新的一頁。
Future<void> pumpOpener(
  WidgetTester tester,
  void Function(BuildContext context) onPressed, {
  String label = 'open',
  ThemeData? theme,
  List<NavigatorObserver> navigatorObservers = const [],
}) => tester.pumpWidget(
  MaterialApp(
    theme: theme,
    navigatorObservers: navigatorObservers,
    home: Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => TextButton(
            onPressed: () => onPressed(context),
            child: Text(label),
          ),
        ),
      ),
    ),
  ),
);

/// 畫一頁空白的，交回那一頁的 [BuildContext]。
Future<BuildContext> pumpHost(WidgetTester tester, {ThemeData? theme}) async {
  final host = GlobalKey();
  await tester.pumpWidget(
    MaterialApp(
      theme: theme ?? buildAppTheme(AppStyle.paper, Brightness.light),
      home: Scaffold(body: SizedBox(key: host)),
    ),
  );
  return host.currentContext!;
}
