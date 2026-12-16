import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/popups/discard_changes_scope.dart';

void main() {
  Future<void> open(
    WidgetTester tester, {
    required ValueNotifier<bool> dirty,
    ValueNotifier<bool>? blocked,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ValueListenableBuilder<bool>(
                    valueListenable: dirty,
                    builder: (_, isDirty, _) => ValueListenableBuilder<bool>(
                      valueListenable: blocked ?? ValueNotifier(false),
                      builder: (_, isBlocked, _) => DiscardChangesScope(
                        dirty: isDirty,
                        blocked: isBlocked,
                        child: const Scaffold(body: Text('表單')),
                      ),
                    ),
                  ),
                ),
              ),
              child: const Text('開'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開'));
    await tester.pumpAndSettle();
  }

  testWidgets('沒改過：返回直接離開', (tester) async {
    await open(tester, dirty: ValueNotifier(false));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('表單'), findsNothing);
    expect(find.text('放棄這次的修改？'), findsNothing);
  });

  testWidgets('改過：返回先問，取消留下，再按一次返回就放棄', (tester) async {
    await open(tester, dirty: ValueNotifier(true));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放棄這次的修改？'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('表單'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放棄這次的修改？'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('表單'), findsNothing);
  });

  testWidgets('iPhone 在提示框上從左緣往右滑：不選任何答案、不放棄', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await open(tester, dirty: ValueNotifier(true));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放棄這次的修改？'), findsOneWidget);

    await tester.dragFrom(const Offset(4, 300), const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(find.text('放棄這次的修改？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('表單'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('改過：按「放棄」離開', (tester) async {
    await open(tester, dirty: ValueNotifier(true));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('放棄'));
    await tester.pumpAndSettle();
    expect(find.text('表單'), findsNothing);
  });

  testWidgets('改回原樣就不問', (tester) async {
    final dirty = ValueNotifier(true);
    await open(tester, dirty: dirty);
    dirty.value = false;
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('表單'), findsNothing);
    expect(find.text('放棄這次的修改？'), findsNothing);
  });

  testWidgets('正在做不能打斷的事：不問、也不離開', (tester) async {
    await open(
      tester,
      dirty: ValueNotifier(true),
      blocked: ValueNotifier(true),
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('表單'), findsOneWidget);
    expect(find.text('放棄這次的修改？'), findsNothing);
  });
}
