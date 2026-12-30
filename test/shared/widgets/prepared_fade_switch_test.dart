import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/fade_switch.dart';
import 'package:night_reader/shared/widgets/prepared_fade_switch.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';

/// [text] 所在那一片現在的透明度；還沒掛上是 null。
double? _opacity(WidgetTester tester, Finder text) => text.evaluate().isEmpty
    ? null
    : tester
          .widget<FadeTransition>(
            find
                .ancestor(of: text, matching: find.byType(FadeTransition))
                .first,
          )
          .opacity
          .value;

Widget _page(Widget child, {bool still = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: still),
    child: Scaffold(body: child),
  ),
);

/// 二十塊排隊建的內容，每一塊建好是一個字。
Widget _blocks(String name) => Column(
  key: ValueKey(name),
  children: [
    for (var i = 0; i < 20; i++)
      CoverRevealSlot(
        placeholder: const SizedBox(height: 20),
        child: SizedBox(height: 20, child: Text('$name$i')),
      ),
  ],
);

void main() {
  for (final ms in [8, 16, 33, 50, 120]) {
    testWidgets('一格 $ms 毫秒：露出來的每一格都不缺內容，等待有上限', (tester) async {
      await tester.pumpWidget(
        _page(const PreparedFadeSwitch(child: Text('舊', key: ValueKey('舊')))),
      );
      await tester.pumpWidget(_page(PreparedFadeSwitch(child: _blocks('新'))));
      var waited = 0;
      while ((_opacity(tester, find.text('新0')) ?? 0) == 0) {
        expect(_opacity(tester, find.text('舊')), 1, reason: '備好前畫面沒動');
        await tester.pump(Duration(milliseconds: ms));
        waited += ms;
        expect(waited, lessThan(1000));
      }
      while (find.text('舊').evaluate().isNotEmpty) {
        expect(
          find.textContaining('新'),
          findsNWidgets(20),
          reason: '露出來時每一塊都在',
        );
        await tester.pump(Duration(milliseconds: ms));
      }
      // 上限之後最多再三格：補完、換上、開始淡。
      expect(
        waited,
        lessThanOrEqualTo(
          PreparedFadeSwitch.longestWait.inMilliseconds + ms * 4,
        ),
      );
    });
  }

  testWidgets('淡入淡出每一格的濃淡和 FadeSwitch 一樣', (tester) async {
    Future<List<(double?, double?)>> play(
      Widget Function(Widget child) wrap,
    ) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_page(wrap(const Text('舊', key: ValueKey(1)))));
      await tester.pumpWidget(_page(wrap(const Text('新', key: ValueKey(2)))));
      final seen = <(double?, double?)>[];
      for (var i = 0; i < 40; i++) {
        final now = (
          _opacity(tester, find.text('舊')),
          _opacity(tester, find.text('新')),
        );
        if (now.$2 case final value? when value > 0) seen.add(now);
        await tester.pump(const Duration(milliseconds: 10));
      }
      return seen;
    }

    final plain = await play((child) => FadeSwitch(child: child));
    final prepared = await play((child) => PreparedFadeSwitch(child: child));
    expect(prepared.take(24), plain.take(24));
    expect(prepared.last, (null, 1.0));
  });

  testWidgets('還在備就又換成別的：只留最後一個；備著的點不到、讀屏不念', (tester) async {
    await tester.pumpWidget(
      _page(const PreparedFadeSwitch(child: Text('舊', key: ValueKey('舊')))),
    );
    await tester.pumpWidget(_page(PreparedFadeSwitch(child: _blocks('甲'))));
    await tester.pump(const Duration(milliseconds: 8));
    expect(find.text('甲0').hitTestable(), findsNothing);
    expect(find.semantics.byLabel('甲0'), findsNothing);
    await tester.pumpWidget(_page(PreparedFadeSwitch(child: _blocks('乙'))));
    expect(find.textContaining('甲'), findsNothing);
    expect(_opacity(tester, find.text('舊')), 1);
    await tester.pumpAndSettle();
    expect(find.text('舊'), findsNothing);
    expect(find.text('乙19'), findsOneWidget);
    expect(find.text('乙0').hitTestable(), findsOneWidget);
  });

  testWidgets('系統關閉動畫時直接到位', (tester) async {
    await tester.pumpWidget(
      _page(
        const PreparedFadeSwitch(child: Text('舊', key: ValueKey('舊'))),
        still: true,
      ),
    );
    await tester.pumpWidget(
      _page(PreparedFadeSwitch(child: _blocks('新')), still: true),
    );
    expect(find.text('舊'), findsNothing);
    expect(find.text('新19'), findsOneWidget);
    expect(_opacity(tester, find.text('新0')), 1);
  });

  test('等待上限短到感覺不出來', () {
    expect(PreparedFadeSwitch.longestWait, lessThan(AppMotion.fade ~/ 4));
  });
}
