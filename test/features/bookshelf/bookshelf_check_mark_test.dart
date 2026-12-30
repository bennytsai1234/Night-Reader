import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

void main() {
  final book = Book(
    bookUrl: 'https://a.example/1',
    origin: 'https://a.example',
    name: '書',
    author: '作者',
  );

  Widget host({
    required bool selecting,
    bool selected = false,
    bool animate = true,
  }) => MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: !animate),
      child: child!,
    ),
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 360,
          child: BookshelfListCard(
            book: book,
            selecting: selecting,
            selected: selected,
          ),
        ),
      ),
    ),
  );

  testWidgets('leaving edit mode halfway keeps the check mark whole', (
    tester,
  ) async {
    Finder above(Type type) => find
        .ancestor(
          of: find.byType(BookshelfCheckMark),
          matching: find.byType(type),
        )
        .first;
    double slot() => tester.getSize(above(ClipRect)).width;
    double opacity() =>
        tester.widget<FadeTransition>(above(FadeTransition)).opacity.value;

    await tester.pumpWidget(host(selecting: false));
    await tester.pumpWidget(host(selecting: true));
    await tester.pump(const Duration(milliseconds: 100));
    // 進場還沒播完就退出。
    await tester.pumpWidget(host(selecting: false));

    var last = slot();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final width = slot();
      // 讓位從當下的寬度接著收，封面不會跳一段。
      expect((width - last).abs(), lessThan(10));
      // 寬度不夠放下整個圓圈時看不到圓圈，不會被邊緣削一半。
      if (width < BookshelfCheckMark.size) expect(opacity(), 0);
      last = width;
    }
    expect(slot(), 0);
  });

  testWidgets('讓出圓圈的位置時，途中每一幀不重建圓圈，只換寬度與濃淡', (tester) async {
    await tester.pumpWidget(host(selecting: false));
    await tester.pumpWidget(host(selecting: true));
    final marks = <int>[];
    var marksBuilt = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is BookshelfCheckMark) marksBuilt++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    while (tester.hasRunningAnimations) {
      marksBuilt = 0;
      await tester.pump(const Duration(milliseconds: 8));
      marks.add(marksBuilt);
    }
    debugOnRebuildDirtyWidget = null;
    expect(marks.length, greaterThan(10));
    expect(marks.toSet(), {0});
  });

  testWidgets('讓出圓圈的位置時，途中只重排卡片裡面，不連外面一起；播完大小照樣跟著內容', (tester) async {
    var laidOut = 0;
    Widget counted({required bool selecting, double scale = 1}) => MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(scale)),
      child: MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              _LayoutCounter(
                onLayout: () => laidOut++,
                child: BookshelfListCard(book: book, selecting: selecting),
              ),
            ],
          ),
        ),
      ),
    );
    final card = find.byType(BookshelfListCard);
    final title = find.text('書');
    await tester.pumpWidget(counted(selecting: false));
    await tester.pumpAndSettle();
    final size = tester.getSize(card);
    final left = tester.getTopLeft(title).dx;

    for (final selecting in [true, false]) {
      await tester.pumpWidget(counted(selecting: selecting));
      laidOut = 0;
      var last = tester.getTopLeft(title).dx;
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final now = tester.getTopLeft(title).dx;
        expect(now, selecting ? greaterThan(last) : lessThan(last));
        expect(tester.getSize(card), size);
        last = now;
      }
      expect(laidOut, 0);
      await tester.pumpAndSettle();
      expect(tester.getSize(card), size);
    }
    expect(tester.getTopLeft(title).dx, left);

    // 不在滑開途中時，字放大照樣撐高。
    await tester.pumpWidget(counted(selecting: false, scale: 3));
    await tester.pumpAndSettle();
    expect(tester.getSize(card).height, greaterThan(size.height));
  });

  testWidgets('the tick and the card tint change together with the fill', (
    tester,
  ) async {
    Widget card({required bool selected}) =>
        host(selecting: true, selected: selected);
    double tickShown() => tester
        .widget<FadeTransition>(
          find
              .ancestor(
                of: find.byIcon(Icons.check_rounded),
                matching: find.byType(FadeTransition),
              )
              .first,
        )
        .opacity
        .value;
    double tintShown() => tester
        .widget<FadeTransition>(
          find.descendant(
            of: find.byKey(const ValueKey('bookshelf-select-tint')),
            matching: find.byType(FadeTransition),
          ),
        )
        .opacity
        .value;

    await tester.pumpWidget(card(selected: false));
    await tester.pumpAndSettle();
    expect(tintShown(), 0);
    expect(tickShown(), 0);

    await tester.pumpWidget(card(selected: true));
    await tester.pump();
    await tester.pump(AppMotion.menu ~/ 2);
    expect(tickShown(), inExclusiveRange(0, 1));
    expect(tintShown(), inExclusiveRange(0, 1));

    await tester.pumpAndSettle();
    expect(tickShown(), 1);
    expect(tintShown(), 1);
  });

  group('with animations turned off', () {
    testWidgets('selecting lands the slot, tick and tint at once', (
      tester,
    ) async {
      await tester.pumpWidget(host(selecting: false, animate: false));
      await tester.pumpWidget(host(selecting: true, animate: false));
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);

      await tester.pumpWidget(
        host(selecting: true, selected: true, animate: false),
      );
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);

      await tester.pumpWidget(host(selecting: false, animate: false));
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('turning animations off mid-change lands it at once', (
      tester,
    ) async {
      await tester.pumpWidget(host(selecting: true));
      await tester.pumpAndSettle();
      await tester.pumpWidget(host(selecting: true, selected: true));
      await tester.pump(AppMotion.menu ~/ 4);
      expect(tester.hasRunningAnimations, isTrue);

      await tester.pumpWidget(
        host(selecting: true, selected: true, animate: false),
      );
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
    });
  });
}

/// 被排版幾次。
class _LayoutCounter extends SingleChildRenderObjectWidget {
  const _LayoutCounter({required this.onLayout, required super.child});

  final VoidCallback onLayout;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLayoutCounter(onLayout);
}

class _RenderLayoutCounter extends RenderProxyBox {
  _RenderLayoutCounter(this.onLayout);

  final VoidCallback onLayout;

  @override
  void performLayout() {
    onLayout();
    super.performLayout();
  }
}
