import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';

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

  /// 打開面板，每一格交給 [onFrame]，直到停下。
  Future<void> open(
    WidgetTester tester,
    List<Widget> children, {
    void Function(int frame)? onFrame,
    Duration frame = const Duration(microseconds: 16667),
    bool screenReader = false,
    bool still = false,
    double keyboard = 0,
    int frames = 40,
  }) async {
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            accessibleNavigation: screenReader,
            disableAnimations: still,
            viewInsets: EdgeInsets.only(bottom: keyboard),
          ),
          child: child!,
        ),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => AppBottomSheet.show<void>(
              context: context,
              title: '面板',
              children: children,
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

  for (final (name, count) in [('比上限矮', 6), ('比上限高', 60)]) {
    testWidgets('內容$name：滑入每一格的上緣都和一次建完時一樣', (tester) async {
      Future<List<Rect>> path({required bool screenReader}) async {
        final rects = <Rect>[];
        await open(
          tester,
          sections(count),
          screenReader: screenReader,
          frame: const Duration(microseconds: 8333),
          onFrame: (_) => rects.add(tester.getRect(sheet)),
        );
        return rects;
      }

      final whole = await path(screenReader: true);
      final paced = await path(screenReader: false);
      expect(whole.first.top, greaterThanOrEqualTo(screen.height));
      expect(whole.last.bottom, closeTo(screen.height, 0.01));
      if (count > 10) expect(whole.last.height, closeTo(800 * 0.9, 0.01));
      for (final (i, rect) in paced.indexed) {
        expect(rect.top, closeTo(whole[i].top, 0.01), reason: '第 $i 格');
        expect(rect.height, closeTo(whole[i].height, 0.01), reason: '第 $i 格');
      }
    });
  }

  testWidgets('第一格只建前幾列，之後一格最多三列；露出來的地方沒有空著的列', (tester) async {
    final counts = <int>[];
    await open(
      tester,
      sections(60),
      onFrame: (i) {
        counts.add(built(tester));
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
    expect(counts.first, 4);
    for (var i = 1; i < counts.length; i++) {
      expect(counts[i] - counts[i - 1], lessThanOrEqualTo(3));
    }
    expect(counts.last, 61);
  });

  testWidgets('讀屏開著、系統關閉動畫時第一格就是完整的', (tester) async {
    await open(tester, sections(20), screenReader: true, frames: 1);
    expect(built(tester), 21);
    await open(tester, sections(20), still: true, frames: 1);
    expect(built(tester), 21);
  });

  testWidgets('只有讀屏資料開著（自動點擊、隨選朗讀）：第一格照樣只建前幾列', (tester) async {
    final semantics = tester.ensureSemantics();
    expect(SemanticsBinding.instance.semanticsEnabled, isTrue);
    await open(tester, sections(20), frames: 1);
    expect(built(tester), lessThan(21));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(built(tester), 21);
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
