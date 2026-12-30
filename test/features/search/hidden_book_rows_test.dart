import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/features/search/hidden_books.dart';
import 'package:night_reader/features/search/widgets/hidden_book_rows.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SlowFailedWrite extends Fake implements SharedPreferences {
  final written = Completer<bool>();

  @override
  Object? get(String key) => null;

  @override
  Future<bool> setStringList(String key, List<String> value) => written.future;

  @override
  Future<bool> remove(String key) async => true;
}

class _Page extends StatefulWidget {
  const _Page();

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> with SingleTickerProviderStateMixin {
  late final _expansion = ExpandableRows<String>(
    vsync: this,
    changed: () => setState(() {}),
  )..open(HiddenBookRows.key);

  @override
  void dispose() {
    _expansion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rows = HiddenBookRows(context, [
      SearchBook(
        bookUrl: 'https://b.example',
        name: '藏起的書',
        origin: 'https://s.example',
      ),
    ], _expansion);
    return ListView(
      children: [
        for (var i = 0; i < rows.length; i++) rows.build(context, i),
        const SizedBox(height: 5000),
      ],
    );
  }
}

void main() {
  tearDown(() => getIt.reset());

  testWidgets('放回沒存成時，那一列已經捲走了照樣說一聲', (tester) async {
    final prefs = _SlowFailedWrite();
    getIt.registerSingleton<HiddenBooks>(HiddenBooks(prefs));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const Scaffold(body: _Page()),
      ),
    );
    await tester.tap(find.text('藏起的書'));
    await tester.pump();
    tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position
        .jumpTo(3000);
    await tester.pump();
    expect(find.text('藏起的書', skipOffstage: false), findsNothing);

    prefs.written.complete(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('書單設定未儲存'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 1));
  });
}
