import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';

void main() {
  Future<Uint8List> pixelsOf(
    WidgetTester tester,
    BookSourceKind kind, {
    String bookName = '詭秘之主',
    Brightness brightness = Brightness.dark,
  }) async {
    final boundary = GlobalKey();
    await tester.pumpWidget(
      Center(
        child: RepaintBoundary(
          key: boundary,
          child: SizedBox(
            width: 60,
            height: 84,
            // 深色畫夜空、淺色畫白天。
            child: Theme(
              data: ThemeData(brightness: brightness),
              child: DefaultBookCover(bookName: bookName, kind: kind),
            ),
          ),
        ),
      ),
    );
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    return (await tester.runAsync(() async {
      final image = await render.toImage();
      try {
        return Uint8List.sublistView((await image.toByteData())!);
      } finally {
        image.dispose();
      }
    }))!;
  }

  testWidgets('漫畫、有聲書畫出和小說不同的夜空，同一類每次一樣', (tester) async {
    final novel = await pixelsOf(tester, BookSourceKind.novel);
    expect(await pixelsOf(tester, BookSourceKind.novel), novel);
    expect(await pixelsOf(tester, BookSourceKind.comic), isNot(novel));
    expect(await pixelsOf(tester, BookSourceKind.audio), isNot(novel));
    expect(await pixelsOf(tester, BookSourceKind.unsupported), novel);
  });

  testWidgets('不在書架上的兩本小說：白天同一片天（雲固定），夜空星星照書名', (tester) async {
    Future<Uint8List> of(String name, Brightness brightness) => pixelsOf(
      tester,
      BookSourceKind.novel,
      bookName: name,
      brightness: brightness,
    );
    expect(
      await of('星河彼岸', Brightness.light),
      await of('夜雨聽書', Brightness.light),
    );
    expect(
      await of('星河彼岸', Brightness.dark),
      isNot(await of('夜雨聽書', Brightness.dark)),
    );
  });

  testWidgets('有聲書的音量條照書名', (tester) async {
    // 白天的天空、太陽與雲每本一樣，兩張圖不同只會是音量條。
    expect(
      await pixelsOf(
        tester,
        BookSourceKind.audio,
        bookName: '星河彼岸',
        brightness: Brightness.light,
      ),
      isNot(
        await pixelsOf(
          tester,
          BookSourceKind.audio,
          bookName: '夜雨聽書',
          brightness: Brightness.light,
        ),
      ),
    );
  });

  testWidgets('夜空每本都有星星：抽到月亮旁邊的位置會重抽', (tester) async {
    // 這兩個書名原本抽到的六個位置都落在月亮旁邊，畫成同一片沒有星星的夜空。
    expect(
      await pixelsOf(tester, BookSourceKind.novel, bookName: '夜讀第1001卷'),
      isNot(
        await pixelsOf(tester, BookSourceKind.novel, bookName: '夜讀第14355卷'),
      ),
    );
  });

  for (final (name, height) in [
    ('夜讀第1001卷', 84.0),
    ('夜讀第14355卷', 84.0),
    ('夜讀第97287卷', 84.0),
    ('夜讀第104卷', 60.0),
  ]) {
    testWidgets('$name 夜空畫五顆星且避開月亮', (tester) async {
      await tester.pumpWidget(
        Theme(
          data: ThemeData.dark(),
          child: DefaultBookCover(bookName: name),
        ),
      );
      final painter = tester
          .widget<CustomPaint>(
            find.descendant(
              of: find.byType(DefaultBookCover),
              matching: find.byType(CustomPaint),
            ),
          )
          .painter!;
      final canvas = _SkyCanvas();
      painter.paint(canvas, Size(60, height));
      expect(canvas.stars, hasLength(5));
      for (final star in canvas.stars) {
        expect(
          (star - Offset(20.4, height * 0.24)).distance,
          greaterThanOrEqualTo(14.4),
        );
        expect(star.dx, inInclusiveRange(0, 60));
        expect(star.dy, inInclusiveRange(0, height * 0.55));
      }
    });
  }

  testWidgets('沒有封面的書照它的類別畫預設封面', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: BookCoverWidget(bookName: '漫畫', kind: BookSourceKind.comic),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(
      tester.widget<DefaultBookCover>(find.byType(DefaultBookCover)).kind,
      BookSourceKind.comic,
    );
  });
}

class _SkyCanvas extends Fake implements Canvas {
  final stars = <Offset>[];

  @override
  void drawCircle(Offset c, double radius, Paint paint) {
    if (radius < 1) stars.add(c);
  }

  @override
  void drawRect(Rect rect, Paint paint) {}

  @override
  void drawPath(Path path, Paint paint) {}
}
