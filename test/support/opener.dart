import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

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
