import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/toc_volumes.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';
import 'package:night_reader/features/book_detail/widgets/book_info_toc_bar.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

import '../../support/tap_reach.dart';

class _TocProvider extends Fake implements BookDetailProvider {
  _TocProvider({required this.isReversed});

  @override
  final bool isReversed;

  @override
  List<BookChapter> get filteredChapters => const [];

  @override
  TocVolumes get tocVolumes => TocVolumes(const []);

  @override
  bool get hasActiveTocSearch => false;

  @override
  void toggleSort() {}
}

void main() {
  Future<Icon> sortIcon(WidgetTester tester, {required bool reversed}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              BookInfoTocBar(
                provider: _TocProvider(isReversed: reversed),
                onSearch: () {},
                onLocateCurrent: () {},
              ),
            ],
          ),
        ),
      ),
    );
    final tooltip = reversed ? '目前倒序' : '目前正序';
    return tester.widget<Icon>(
      find.descendant(of: find.byTooltip(tooltip), matching: find.byType(Icon)),
    );
  }

  testWidgets('排序鈕是上下箭頭，不是長得像下載、上傳的箭頭加一條線；倒序時是強調色', (tester) async {
    final forward = await sortIcon(tester, reversed: false);
    final reversed = await sortIcon(tester, reversed: true);
    final primary = Theme.of(tester.element(find.byType(Scaffold)))
        .colorScheme
        .primary;

    for (final icon in [forward, reversed]) {
      expect(icon.icon, Icons.swap_vert_rounded);
    }
    expect(forward.color, isNot(primary));
    expect(reversed.color, primary);
  });

  testWidgets('目錄圓鈕維持 34，四邊可點到 44，相鄰兩顆各管到間距中線', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              BookInfoTocBar(
                provider: _TocProvider(isReversed: false),
                onSearch: () {},
                onLocateCurrent: () {},
              ),
            ],
          ),
        ),
      ),
    );
    final buttons = find.byType(GlassIconButton);
    expect(buttons, findsNWidgets(3));
    final rects = [for (var i = 0; i < 3; i++) tester.getRect(buttons.at(i))];
    // 看得到的圓鈕：34 的圓、離右邊 16、彼此隔 10、上下各離列 14。
    expect(rects.last.right, 800 - AppGrouped.margin);
    expect(rects[0].size, const Size.square(34));
    expect(rects[1].left - rects[0].right, 10);
    expect(rects[2].left - rects[1].right, 10);
    expect(rects[0].top, AppGrouped.sectionGap);
    expect(
      tester.getCenter(find.textContaining('目錄（共')).dy,
      rects[0].center.dy,
      reason: '章數字樣還是和圓鈕上下置中',
    );

    for (var i = 0; i < 3; i++) {
      final far = reach(tester, rects[i], buttons.at(i), max: 12);
      expect(far.top, closeTo(5, 0.5));
      expect(far.bottom, closeTo(5, 0.5));
      expect(far.left, closeTo(5, 0.5));
      expect(far.right, closeTo(5, 0.5));
      if (i > 0) {
        final middle = rects[i].centerLeft - const Offset(5, 0);
        expect(
          tapReaches(tester, middle - const Offset(0.1, 0), buttons.at(i - 1)),
          isTrue,
        );
        expect(
          tapReaches(tester, middle + const Offset(0.1, 0), buttons.at(i)),
          isTrue,
        );
      }
    }
  });
}
