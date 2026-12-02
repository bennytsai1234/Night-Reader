import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/toc_volumes.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';
import 'package:night_reader/features/book_detail/widgets/book_info_toc_bar.dart';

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
}
