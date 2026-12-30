import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import '../../../support/opener.dart';

/// 面板滑入時先畫骨架（[AppBottomSheet.skeletonEntrance]）；開著途中才換上的
/// 內容直接畫，不再閃一次骨架。
void main() {
  final skeleton = find.byType(SkeletonShapes);
  final content = ValueNotifier('甲');

  List<Widget> rows(String name) => [
    GroupedSection(
      children: [
        for (var i = 0; i < 4; i++) GroupedRow(title: '$name$i', onTap: () {}),
      ],
    ),
  ];

  /// 打開 [builder] 畫的面板，等它停下，再把內容從甲換成乙。
  Future<void> swapWhileOpen(
    WidgetTester tester,
    Widget Function(String name) builder,
  ) async {
    content.value = '甲';
    await pumpOpener(
      tester,
      (context) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => ValueListenableBuilder(
          valueListenable: content,
          builder: (_, name, _) => builder(name),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('甲0'), findsOneWidget);
    content.value = '乙';
    for (var frame = 1; frame <= 30; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(skeleton, findsNothing, reason: '換上後第 $frame 格閃了骨架');
      expect(find.text('乙0'), findsOneWidget, reason: '換上後第 $frame 格');
    }
  }

  testWidgets('面板開著途中換一份內容，直接換上', (tester) async {
    await swapWhileOpen(
      tester,
      (name) => AppBottomSheet(
        title: '面板',
        skeletonEntrance: true,
        children: rows(name),
      ),
    );
  });

  testWidgets('面板開著途中整個面板換成另一個，直接換上', (tester) async {
    await swapWhileOpen(
      tester,
      (name) => AppBottomSheet(
        key: ValueKey(name),
        title: '面板',
        skeletonEntrance: true,
        children: rows(name),
      ),
    );
  });

  testWidgets('沒說是打開時的內容，滑到位才掛上的直接畫', (tester) async {
    await swapWhileOpen(
      tester,
      (name) => Material(
        child: GroupedSheetContent(
          key: ValueKey(name),
          padding: EdgeInsets.zero,
          background: Colors.white,
          children: rows(name),
        ),
      ),
    );
  });
}
