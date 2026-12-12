import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

void main() {
  Future<ThemeData> pumpLine(
    WidgetTester tester,
    AppStyle style,
    Brightness brightness,
    AppAccent accent,
  ) async {
    final theme = buildAppTheme(style, brightness, accent: accent);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 100,
              child: BookshelfProgressLine(
                book: Book(
                  bookUrl: 'u',
                  origin: 'o',
                  name: '書',
                  totalChapterNum: 10,
                  chapterIndex: 4,
                  durChapterTime: 1,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // 換主題有漸變，等它播完才讀得到新色。
    await tester.pumpAndSettle();
    return theme;
  }

  /// （底軌、填色）：底軌是最外層那條，填色在它裡面。
  (Color, Color) colors(WidgetTester tester) {
    final boxes = tester
        .widgetList<Container>(
          find.descendant(
            of: find.byType(BookshelfProgressLine),
            matching: find.byType(Container),
          ),
        )
        .map((c) => (c.decoration! as BoxDecoration).color!)
        .toList();
    return (boxes.first, boxes.last);
  }

  testWidgets('牛皮淺色：底軌照定色，填色跟著強調色', (tester) async {
    for (final accent in [AppAccent.tea, AppAccent.sky, AppAccent.theme]) {
      final theme = await pumpLine(
        tester,
        AppStyle.kraft,
        Brightness.light,
        accent,
      );
      final (track, fill) = colors(tester);
      expect(track, const Color(0xFFE8D5B4), reason: accent.label);
      expect(fill, theme.colorScheme.primary, reason: accent.label);
      expect(fill, accent.light ?? AppStyle.kraft.light.primary);
    }
  });

  testWidgets('其他風格與深色：底軌是分隔線色的一半', (tester) async {
    for (final (style, brightness) in [
      (AppStyle.paper, Brightness.light),
      (AppStyle.kraft, Brightness.dark),
    ]) {
      final theme = await pumpLine(tester, style, brightness, AppAccent.tea);
      final (track, fill) = colors(tester);
      final chrome = theme.extension<AppChrome>()!;
      expect(track, chrome.separator.withValues(alpha: 0.5));
      expect(fill, theme.colorScheme.primary);
    }
  });
}
