import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_step.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/features/book_detail/widgets/book_toc_chapter_row.dart';
import 'package:night_reader/features/search/widgets/hidden_book_rows.dart';
import 'package:night_reader/features/source_manager/ai_repair/source_repair_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/book/toc_volume_row.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

/// 點開的列：裡面的字和上一層的字同一條左緣，箭頭和其他列的控件同一條右緣；
/// 拉開與收起的每一格，字都不左右動、不疊在一起，分隔線不閃。
void main() {
  const screen = Size(393, 852);

  final cases = <String, _Build>{
    '目錄分卷': (context, expansion) => GroupedSection(
      children: [
        TocVolumeRow(
          title: '上一層',
          count: 2,
          collapsed: !expansion.isOpen('a'),
          turn: expansion.turnOf('a'),
          onToggle: () => expansion.toggle(context, 'a'),
        ),
        ...expansion.rowsOf(
          context,
          'a',
          count: 2,
          row: (i) => BookTocChapterRow(
            title: '裡面$i',
            isCurrent: i == 0,
            isLocked: false,
            onTap: () {},
          ),
        ),
      ],
    ),
    '已隱藏': (context, expansion) {
      final rows = HiddenBookRows(context, [
        for (var i = 0; i < 2; i++)
          SearchBook(
            bookUrl: 'https://b$i.example',
            name: '裡面$i',
            origin: 'https://s.example',
          ),
      ], expansion);
      return Column(
        children: [
          for (var i = 0; i < rows.length; i++) rows.build(context, i),
        ],
      );
    },
    '經過': (context, expansion) => aiStepsHistory(
      context,
      steps: [
        for (var i = 0; i < 2; i++)
          AiRepairStep('裡面$i', state: AiRepairStepState.done),
      ],
      expansion: expansion,
    )!,
  };

  for (final MapEntry(key: name, value: build) in cases.entries) {
    testWidgets('$name：展開的內容和上一層對齊，途中不位移、不重疊', (tester) async {
      tester.view.physicalSize = screen;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Scaffold(body: SingleChildScrollView(child: _Page(build))),
        ),
      );
      final parent = find.text(switch (name) {
        '目錄分卷' => '上一層',
        _ => name,
      });
      final chevron = find.byType(ExpandChevron);
      final start = tester.getTopLeft(parent);
      final chevronAt = tester.getRect(chevron);
      final contentRight =
          screen.width - AppGrouped.margin - AppGrouped.rowPadding;
      expect(chevronAt.right, contentRight, reason: '箭頭在卡片內容的右緣');

      Iterable<Rect> lines() => find
          .byType(InsetSeparator)
          .evaluate()
          .map((e) => tester.getRect(find.byWidget(e.widget)));

      var seen = 0;
      Future<void> watch({required bool opening}) async {
        await tester.tap(parent);
        await tester.pump();
        for (var i = 0; i < 24; i++) {
          final at = '$name ${opening ? '拉開' : '收起'}第 $i 格';
          expect(tester.getTopLeft(parent), start, reason: at);
          expect(tester.getRect(chevron), chevronAt, reason: at);
          final texts = [parent, find.text('裡面0'), find.text('裡面1')];
          if (texts.last.evaluate().isNotEmpty) {
            seen++;
            expect(lines(), isNotEmpty, reason: at);
            for (var t = 1; t < texts.length; t++) {
              final box = tester.getRect(texts[t]);
              expect(box.left, moreOrLessEquals(start.dx), reason: at);
              expect(box.right, lessThanOrEqualTo(contentRight), reason: at);
              expect(
                box.top,
                greaterThanOrEqualTo(tester.getRect(texts[t - 1]).bottom),
                reason: at,
              );
            }
          }
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
      }

      await watch(opening: true);
      expect(seen, greaterThan(20), reason: '第一格就在，不是播完才出現');
      // 上下留白和一般單行列一樣。
      final first = tester.getRect(find.text('裡面0'));
      final last = tester.getRect(find.text('裡面1'));
      final card = tester.getRect(find.byType(ClipRRect).last);
      expect(
        card.bottom - last.bottom,
        moreOrLessEquals(first.top - lines().first.bottom, epsilon: 0.6),
      );
      await watch(opening: false);
      expect(find.text('裡面0'), findsNothing);
    });
  }
}

typedef _Build = Widget Function(
  BuildContext context,
  ExpandableRows<String> expansion,
);

class _Page extends StatefulWidget {
  const _Page(this.build);

  final _Build build;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> with TickerProviderStateMixin {
  late final _expansion = ExpandableRows<String>(
    vsync: this,
    changed: () => setState(() {}),
  );

  @override
  void dispose() {
    _expansion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.build(context, _expansion);
}
