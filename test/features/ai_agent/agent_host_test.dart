import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/ai_agent/agent_host.dart';

void main() {
  testWidgets('the fab shows on a normal page', (tester) async {
    final observer = AgentFabObserver();
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        home: AgentFabHost(observer: observer, child: const SizedBox()),
      ),
    );
    await tester.pump(); // 讓 overlay entry 插入。
    expect(find.byTooltip('AI Agent'), findsOneWidget);
  });

  testWidgets('the fab hides when a reader route is pushed', (tester) async {
    final observer = AgentFabObserver();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        navigatorObservers: [observer],
        home: AgentFabHost(observer: observer, child: const SizedBox()),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('AI Agent'), findsOneWidget);
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: 'reader'),
        builder: (_) => const Scaffold(body: Text('reader')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('AI Agent'), findsNothing);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byTooltip('AI Agent'), findsOneWidget);
  });

  testWidgets('the fab hides when the keyboard opens', (tester) async {
    final observer = AgentFabObserver();
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(viewInsets: EdgeInsets.only(bottom: 300)),
        child: MaterialApp(
          navigatorObservers: [observer],
          home: AgentFabHost(observer: observer, child: const SizedBox()),
        ),
      ),
    );
    expect(find.byTooltip('AI Agent'), findsNothing);
  });
}
