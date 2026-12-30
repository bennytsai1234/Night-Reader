import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/lists/paced_rows.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

/// 底部面板打開的頭幾格：列分幾格建，滑入的軌跡和一次建完時一樣
/// （ADR 0037 策略一）。
void main() {
  const screen = Size(400, 800);

  /// 各種高度的列：一般、有副標、長標題折行、帶開關、帶勾選、列首圖示、
  /// 右側數值；[count] 列。
  List<Widget> sections(int count, {Widget? extra}) => [
    GroupedSection(
      children: [
        for (var i = 0; i < count; i++)
          switch (i % 7) {
            0 => GroupedRow(title: '列$i', onTap: () {}),
            1 => GroupedRow(title: '列$i', subtitle: '副標'),
            2 => GroupedRow(title: '列$i${'很長的標題' * 9}', showChevron: false),
            3 => GroupedSwitchRow(title: '列$i', value: true, onChanged: (_) {}),
            4 => GroupedCheckRow(
              title: '列$i',
              subtitle: 'https://example.com',
              selected: true,
              onTap: () {},
            ),
            5 => GroupedRow(
              title: '列$i',
              leading: const Icon(Icons.info_outline, size: 22),
              trailing: const LoadingSpinner(size: 22),
            ),
            _ => GroupedRow(title: '列$i', value: '數值', heading: true),
          },
      ],
    ),
    GroupedSection(
      children: [
        const GroupedRow(title: '下一張卡'),
        ?extra,
      ],
    ),
  ];

  /// 同樣的內容，每一列包一層：高度算不準的列不排隊，第一格就一次建完。
  List<Widget> whole(List<Widget> items) => [
    for (final section in items.cast<GroupedSection>())
      section.withRows([
        for (final row in section.children) SizedBox(child: row),
      ]),
  ];

  /// 打開面板，每一格交給 [onFrame]，直到停下。
  Future<void> open(
    WidgetTester tester,
    List<Widget> children, {
    void Function(int frame)? onFrame,
    Duration frame = const Duration(microseconds: 16667),
    bool services = false,
    bool still = false,
    double keyboard = 0,
    int frames = 40,
    double? width,
    Widget? scrollable,
  }) async {
    tester.view.physicalSize = Size(width ?? screen.width, screen.height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            accessibleNavigation: services,
            disableAnimations: still,
            viewInsets: EdgeInsets.only(bottom: keyboard),
          ),
          child: child!,
        ),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => AppBottomSheet.showCustom<void>(
              context: context,
              isScrollControlled: true,
              builder: (_) => AppBottomSheet(
                title: '面板',
                scrollableContent: scrollable,
                children: children,
              ),
            ),
            child: const Text('打開'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打開'));
    for (var i = 0; i < frames; i++) {
      await tester.pump(i == 0 ? Duration.zero : frame);
      onFrame?.call(i);
    }
  }

  final sheet = find.byType(AppBottomSheet);
  int built(WidgetTester tester) => find
      .descendant(
        of: sheet,
        matching: find.byType(GroupedRow, skipOffstage: false),
        skipOffstage: false,
      )
      .evaluate()
      .length;

  /// 還只佔著高度、沒有內容的列。
  Iterable<Rect> emptyRows(WidgetTester tester) => find
      .descendant(
        of: find.byType(LaterRow, skipOffstage: false),
        matching: find.byWidgetPredicate(
          (widget) => widget is SizedBox && widget.child == null,
          skipOffstage: false,
        ),
        skipOffstage: false,
      )
      .evaluate()
      .where((element) {
        var direct = false;
        element.visitAncestorElements((parent) {
          direct = parent.widget is LaterRow;
          return false;
        });
        return direct;
      })
      .map((element) => element.renderObject! as RenderBox)
      .map((box) => box.localToGlobal(Offset.zero) & box.size);

  for (final (name, count) in [('比上限矮', 6), ('比上限高', 60)]) {
    testWidgets('內容$name：滑入每一格的上緣都和一次建完時一樣', (tester) async {
      Future<List<Rect>> path(List<Widget> children) async {
        final rects = <Rect>[];
        await open(
          tester,
          children,
          frame: const Duration(microseconds: 8333),
          onFrame: (_) => rects.add(tester.getRect(sheet)),
        );
        return rects;
      }

      final reference = await path(whole(sections(count)));
      final paced = await path(sections(count));
      expect(reference.first.top, greaterThanOrEqualTo(screen.height));
      expect(reference.last.bottom, closeTo(screen.height, 0.01));
      if (count > 10) expect(reference.last.height, closeTo(800 * 0.9, 0.01));
      for (final (i, rect) in paced.indexed) {
        expect(rect.top, closeTo(reference[i].top, 0.01), reason: '第 $i 格');
        expect(
          rect.height,
          closeTo(reference[i].height, 0.01),
          reason: '第 $i 格',
        );
      }
    });
  }

  testWidgets('第一格一列都不建，之後一格最多三列；露出來的地方沒有空著的列', (tester) async {
    final counts = <int>[];
    await open(
      tester,
      sections(60),
      onFrame: (i) {
        counts.add(built(tester));
        if (i == 0) return;
        // 面板露出來的部分：從頁首下面到畫面底，每一段都有列。
        final rows = find
            .descendant(of: sheet, matching: find.byType(GroupedRow))
            .evaluate()
            .map((element) => element.renderObject! as RenderBox)
            .map((box) => box.localToGlobal(Offset.zero) & box.size)
            .toList();
        if (rows.length >= 61) return;
        final bottom = rows
            .map((r) => r.bottom)
            .reduce((a, b) => a > b ? a : b);
        expect(bottom, greaterThanOrEqualTo(screen.height), reason: '第 $i 格');
      },
    );
    expect(counts.first, 0);
    for (var i = 1; i < counts.length; i++) {
      expect(counts[i] - counts[i - 1], lessThanOrEqualTo(3));
    }
    expect(counts.last, 61);
  });

  for (final gap in [8, 16, 33, 50, 120]) {
    testWidgets('手機忙、每 $gap 毫秒才畫一格：面板露出來的地方沒有空著的列，最後全部建好', (tester) async {
      final texts = [for (var i = 0; i < 60; i++) TextEditingController()];
      addTearDown(() {
        for (final text in texts) {
          text.dispose();
        }
      });
      for (final row in <Widget Function(int)>[
        (i) => GroupedRow(title: '列$i'),
        (i) => GroupedTextFieldRow(label: '欄位$i', controller: texts[i]),
        (i) => GroupedRow(title: '列$i${'很長的說明' * 12}'),
      ]) {
        await open(
          tester,
          [
            GroupedSection(children: [for (var i = 0; i < 60; i++) row(i)]),
          ],
          frame: Duration(milliseconds: gap),
          frames: 600 ~/ gap,
          onFrame: (i) => expect(
            emptyRows(tester).where((rect) => rect.top < screen.height),
            isEmpty,
            reason: '第 $i 格',
          ),
        );
        expect(tester.getRect(sheet).bottom, closeTo(screen.height, 0.01));
        await tester.pumpAndSettle();
        expect(emptyRows(tester), isEmpty);
      }
    });
  }

  for (final lazy in [false, true]) {
    testWidgets('面板還在滑入就很快地捲清單：捲進來的列都建好了（${lazy ? '捲到才掛上' : '一次全掛上'}的清單）', (
      tester,
    ) async {
      for (final gap in [8, 16, 33, 50]) {
        await open(
          tester,
          lazy
              ? const []
              : [
                  GroupedSection(
                    children: [
                      for (var i = 0; i < 60; i++) GroupedRow(title: '列$i'),
                    ],
                  ),
                ],
          scrollable: lazy
              ? PacedRows(
                  unseen: AppBottomSheet.isOpening,
                  builder: (context, pace) => ListView.builder(
                    shrinkWrap: true,
                    itemCount: 60,
                    itemBuilder: (context, i) =>
                        pace.row(context, GroupedRow(title: '列$i'), 360),
                  ),
                )
              : null,
          frames: 3,
          frame: Duration(milliseconds: gap),
        );
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(of: sheet, matching: find.byType(Scrollable))
                  .last,
            )
            .position;
        for (var t = 0; t < 300; t += gap) {
          position.jumpTo(math.min(position.pixels + 90, 1200));
          await tester.pump(Duration(milliseconds: gap));
          final area = tester.getRect(sheet);
          expect(
            emptyRows(tester)
                .where((r) => r.bottom > area.top && r.top < screen.height),
            isEmpty,
            reason: '每格 $gap 毫秒，$t 毫秒',
          );
        }
        await tester.pumpAndSettle();
        expect(emptyRows(tester), isEmpty);
      }
    });
  }

  testWidgets('內容比上限高：第一格不量面板下緣以外的列有多高，面板一樣高', (tester) async {
    final measured = <int>{};
    await open(tester, [
      GroupedSection(
        children: [
          for (var i = 0; i < 60; i++)
            _MeasuredRow(onMeasure: () => measured.add(i)),
        ],
      ),
    ], frames: 1);
    expect(measured, isNotEmpty);
    // 每列 100 高，面板最高 720。
    expect(measured.reduce((a, b) => a > b ? a : b), lessThanOrEqualTo(8));
    expect(tester.getSize(sheet).height, closeTo(800 * 0.9, 0.01));
    await tester.pumpAndSettle();
    expect(tester.getSize(sheet).height, closeTo(800 * 0.9, 0.01));
  });

  testWidgets('系統關閉動畫時第一格就是完整的', (tester) async {
    await open(tester, sections(20), still: true, frames: 1);
    expect(built(tester), 21);
  });

  // Android 上任何無障礙服務讀過一次畫面，引擎就把 `accessibleNavigation` 開著
  // （AccessibilityBridge.java:804），不限讀屏：自動點擊、隨選朗讀的手機也是。
  testWidgets('讀屏與其他無障礙服務開著：第一格照樣先不建，最後讀屏拿得到每一列', (tester) async {
    final semantics = tester.ensureSemantics();
    expect(SemanticsBinding.instance.semanticsEnabled, isTrue);
    await open(tester, sections(20), services: true, frames: 1);
    expect(built(tester), 0);
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(built(tester), 21);
    final seen = <int>{};
    void read() {
      for (var i = 0; i < 20; i++) {
        final row = find.semantics.byLabel(RegExp('列$i(?![0-9])'));
        if (row.evaluate().isNotEmpty) seen.add(i);
      }
    }

    read();
    final position = tester
        .state<ScrollableState>(
          find.descendant(of: sheet, matching: find.byType(Scrollable)).last,
        )
        .position;
    for (var i = 0; i < 10 && position.extentAfter > 0; i++) {
      tester.semantics.scrollUp();
      for (var f = 0; f < 40; f++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      read();
    }
    expect(position.extentAfter, 0);
    expect(seen, hasLength(20));
    semantics.dispose();
  });

  testWidgets('輸入框第一格就在、拿得到焦點，內容讓開鍵盤', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await open(
      tester,
      sections(
        3,
        extra: TextField(key: const ValueKey('field'), focusNode: focus),
      ),
      keyboard: 300,
      onFrame: (i) {
        expect(find.byKey(const ValueKey('field')), findsOneWidget);
        if (i == 0) focus.requestFocus();
        if (i == 1) expect(focus.hasFocus, isTrue);
      },
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('field'))).bottom,
      lessThanOrEqualTo(screen.height - 300),
    );
  });

  testWidgets('填寫表單的面板：第一格一個輸入框都不建，滑入的軌跡不變；'
      '一打開就要焦點的照舊第一格就在', (tester) async {
    final texts = [
      for (var i = 0; i < 8; i++)
        TextEditingController(text: i == 7 ? '很長的簡介，會折成好幾行。' * 12 : '內容$i'),
    ];
    addTearDown(() {
      for (final text in texts) {
        text.dispose();
      }
    });
    List<Widget> form({bool autofocus = false}) => [
      GroupedSection(
        children: [
          for (var i = 0; i < 7; i++)
            GroupedTextFieldRow(
              label: '欄位$i',
              controller: texts[i],
              autofocus: autofocus && i == 6,
            ),
        ],
      ),
      GroupedSection(
        children: [
          GroupedTextFieldRow(controller: texts[7], minLines: 3, maxLines: 8),
        ],
      ),
    ];
    final fields = find.byType(EditableText, skipOffstage: false);

    Future<(List<Rect>, List<int>)> path(List<Widget> children) async {
      final rects = <Rect>[];
      final counts = <int>[];
      await open(
        tester,
        children,
        frame: const Duration(microseconds: 8333),
        onFrame: (_) {
          rects.add(tester.getRect(sheet));
          counts.add(fields.evaluate().length);
        },
      );
      return (rects, counts);
    }

    final (reference, all) = await path(whole(form()));
    final (paced, counts) = await path(form());
    expect(all.first, 8);
    expect(counts.first, 0);
    expect(counts[3], 8);
    for (final (i, rect) in paced.indexed) {
      expect(rect.top, closeTo(reference[i].top, 0.01), reason: '第 $i 格');
      expect(rect.height, closeTo(reference[i].height, 0.01), reason: '第 $i 格');
    }

    await open(tester, form(autofocus: true), frames: 2);
    expect(
      tester
          .widgetList<EditableText>(fields)
          .any((field) => field.focusNode.hasFocus),
      isTrue,
    );
  });

  testWidgets('多行輸入框剛好排滿一行時，面板第一格就一樣高', (tester) async {
    final text = TextEditingController();
    addTearDown(text.dispose);
    List<Widget> form() => [
      GroupedSection(
        children: [
          GroupedTextFieldRow(controller: text, minLines: 1, maxLines: 8),
        ],
      ),
    ];
    Future<double> firstHeight(List<Widget> children, double width) async {
      await open(tester, children, frames: 1, width: width);
      return tester.getRect(sheet).height;
    }

    // 各種手機寬度；行尾剩下的空間不到游標寬時，最後一個字換到下一行。
    for (var width = 393.0; width < 409; width++) {
      for (var i = 20; i <= 25; i++) {
        text.text = '字' * i;
        expect(
          await firstHeight(form(), width),
          closeTo(await firstHeight(whole(form()), width), 0.01),
          reason: '寬 $width、$i 個字',
        );
      }
    }
  });

  testWidgets('滑入途中點剛露出來的輸入框：點得到，面板照舊滑到底、其他列補上時不會丟掉焦點；'
      '之後點晚建的那一個照常聚焦、打得進字', (tester) async {
    final texts = [for (var i = 0; i < 12; i++) TextEditingController()];
    addTearDown(() {
      for (final text in texts) {
        text.dispose();
      }
    });
    final form = [
      GroupedSection(
        children: [
          for (final (i, text) in texts.indexed)
            GroupedTextFieldRow(label: '欄位$i', controller: text),
        ],
      ),
    ];
    final fields = find.byType(EditableText, skipOffstage: false);
    Finder field(int i) => find.byWidgetPredicate(
      (widget) => widget is EditableText && widget.controller == texts[i],
      skipOffstage: false,
    );

    await open(
      tester,
      form,
      frame: const Duration(milliseconds: 50),
      frames: 3,
    );
    final shown = fields.evaluate().length;
    expect(shown, inExclusiveRange(0, 12), reason: '還有沒建的才算數');
    expect(tester.getCenter(field(0)).dy, lessThan(screen.height));
    await tester.tapAt(tester.getCenter(field(0)));
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(fields, findsNWidgets(12));
    expect(tester.widget<EditableText>(field(0)).focusNode.hasFocus, isTrue);

    await tester.tapAt(tester.getCenter(field(7)));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(field(7)).focusNode.hasFocus, isTrue);
    tester.testTextInput.enterText('新的內容');
    await tester.pump();
    expect(texts[7].text, '新的內容');
    expect(texts[0].text, isEmpty);
  });

  testWidgets('滑入途中改內容：狀態照新的畫，之後多出來的列馬上建', (tester) async {
    final more = ValueNotifier(false);
    addTearDown(more.dispose);
    await open(tester, const [], frames: 1);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => AppBottomSheet.showCustom<void>(
              context: context,
              isScrollControlled: true,
              builder: (_) => ValueListenableBuilder(
                valueListenable: more,
                builder: (_, value, _) => AppBottomSheet(
                  title: '面板',
                  children: [
                    GroupedSection(
                      children: [
                        for (var i = 0; i < (value ? 14 : 12); i++)
                          GroupedSwitchRow(
                            title: '列$i',
                            value: value,
                            onChanged: (_) {},
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            child: const Text('打開'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打開'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 8));
    more.value = true;
    await tester.pumpAndSettle();
    expect(built(tester), 14);
    expect(
      tester
          .widgetList<GroupedSwitch>(find.byType(GroupedSwitch))
          .map((row) => row.value),
      everyElement(isTrue),
    );
  });
}

/// 一百高的列，記下有沒有被量過高度。
class _MeasuredRow extends StatelessWidget implements PaceableRow {
  const _MeasuredRow({required this.onMeasure});

  final VoidCallback onMeasure;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    onMeasure();
    return const GroupedItemShape(100);
  }

  @override
  Widget build(BuildContext context) => const SizedBox(height: 100);
}
