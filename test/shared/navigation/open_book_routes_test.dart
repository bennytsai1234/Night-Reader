import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/navigation/open_book_routes.dart';

/// 只看路由本身，不建閱讀器。
class _BookRoute extends BookOpenRoute {
  _BookRoute(String id)
    : super(
        book: Book(bookUrl: 'https://s.example/$id', name: id),
      );

  @override
  Widget buildContent(BuildContext context) => Text(book.name);
}

void main() {
  testWidgets('換源換了一本、上面蓋著別的頁面，都認得正在看的書', (tester) async {
    final routes = OpenBookRoutes();
    addTearDown(routes.dispose);
    Future<NavigatorState> open(Key key) async {
      await tester.pumpWidget(
        MaterialApp(
          key: key,
          navigatorObservers: [routes],
          home: const Text('書架'),
        ),
      );
      return tester.state<NavigatorState>(find.byType(Navigator));
    }

    var navigator = await open(const ValueKey(1));
    expect(routes.reading, isNull);

    final before = _BookRoute('a');
    unawaited(navigator.push(before));
    await tester.pumpAndSettle();
    final after = _BookRoute('b');
    unawaited(navigator.pushReplacement(after));
    await tester.pumpAndSettle();
    expect(routes.reading, same(after));
    expect(routes.contains(before), isFalse);

    final page = MaterialPageRoute<void>(builder: (_) => const Text('設定'));
    unawaited(navigator.push(page));
    await tester.pumpAndSettle();
    expect(routes.top, same(page));
    expect(routes.reading, same(after));

    // 整個 App 重建（啟動失敗後重試）：舊的書不算還開著。
    navigator = await open(const ValueKey(2));
    expect(navigator.mounted, isTrue);
    expect(routes.reading, isNull);
  });
}
