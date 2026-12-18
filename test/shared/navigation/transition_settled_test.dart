import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

/// 等過換頁的頁面：進場播完時記下，之後每建一次加一。
class _WaitingPage extends StatefulWidget {
  const _WaitingPage({required this.onBuild});

  final VoidCallback onBuild;

  @override
  State<_WaitingPage> createState() => _WaitingPageState();
}

class _WaitingPageState extends State<_WaitingPage> {
  Future<void>? _entered;
  bool settled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entered ??= TransitionSettled.entered(context).then((_) {
      if (mounted) setState(() => settled = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    widget.onBuild();
    return Scaffold(
      appBar: const GlassNavHeader(title: '等過換頁'),
      body: Center(child: Text(settled ? '播完' : '進場中')),
    );
  }
}

void main() {
  testWidgets('a page that waited for its entrance is not rebuilt when '
      'another page covers it and goes away', (tester) async {
    var builds = 0;
    late BuildContext home;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Builder(
          builder: (context) {
            home = context;
            return const Scaffold(body: Text('主頁'));
          },
        ),
      ),
    );
    Navigator.push(
      home,
      MaterialPageRoute<void>(
        builder: (_) => _WaitingPage(onBuild: () => builds++),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('進場中'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('播完'), findsOneWidget);
    final before = builds;

    Navigator.push(
      tester.element(find.text('播完')),
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('上面那頁')),
      ),
    );
    await tester.pumpAndSettle();
    final covered = tester.element(find.text('播完', skipOffstage: false));
    var uncovered = false;
    final returned = TransitionSettled.uncovered(covered)
        .then((_) => uncovered = true);
    Navigator.pop(tester.element(find.text('上面那頁')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(uncovered, isFalse);
    await tester.pumpAndSettle();
    expect(uncovered, isTrue);
    await returned;

    // 原本等換頁用 ModalRoute.of，路由狀態一變（被蓋住、露出來）整頁就重建。
    expect(builds, before);
    // 返回鈕照樣在。
    expect(find.byTooltip('返回'), findsOneWidget);
  });

  testWidgets('進場途中返回也會結束等待', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: nav, home: const Scaffold()),
    );
    final route = MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('途中返回')),
    );
    nav.currentState!.push(route);
    await tester.pump();
    final context = tester.element(find.text('途中返回', skipOffstage: false));
    var finished = false;
    final entered = TransitionSettled.entered(context)
        .then((_) => finished = true);
    await tester.pump(const Duration(milliseconds: 100));
    expect(finished, isFalse);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(finished, isTrue);
    await entered;
  });
}
