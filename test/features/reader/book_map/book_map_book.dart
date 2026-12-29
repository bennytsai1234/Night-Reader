// 讀過的地圖測試用的書：真的資料庫、真的閱讀頁。
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/chapter_trace.dart';
import 'package:night_reader/core/models/reading/return_place.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/features/reader/book_map/book_map_camera.dart';
import 'package:night_reader/features/reader/book_map/book_map_ink.dart';
import 'package:night_reader/shared/theme/app_style.dart';

import '../../../support/app_harness.dart';

const mapBookName = '長夜行舟';
const _bookUrl = 'https://www.example.com/book/map/';

String mapChapterText(int chapter) => [
  for (var p = 0; p < 14 + chapter * 7 % 23; p++)
    p % 5 == 3
        ? '「第 $chapter 章說到第 $p 句。」'
        : '第 $chapter 章第 $p 段，夜裡行船的人把燈掛在桅上，水聲一陣一陣，書頁翻得很慢，字句在燈下慢慢展開。',
].join('\n');

/// 開一本 [chapters] 章的書，停在 [at] 章。[missing] 是還沒下載的章，
/// [volumes] 是分卷的那一列。
Future<void> openMapBook(
  WidgetTester tester, {
  int chapters = 40,
  int at = 12,
  Set<int> missing = const {},
  Set<int> volumes = const {},
  Set<int> locked = const {},
  Map<String, Object> prefs = const {},
  String Function(int chapter)? title,
}) async {
  setUpPhone(tester);
  await tester.runAsync(() async {
    await setUpApp(prefs: prefs);
    await getIt<BookSourceDao>().upsertAll([
      BookSource(bookSourceUrl: kOrigin, bookSourceName: '範例書閣'),
    ]);
    final toc = [
      for (var i = 0; i < chapters; i++)
        BookChapter(
          url: volumes.contains(i) ? '第 $i 卷$i' : '${_bookUrl}c$i.html',
          title: title?.call(i) ?? '第 ${i + 1} 章',
          bookUrl: _bookUrl,
          index: i,
          isVolume: volumes.contains(i),
          isVip: locked.contains(i),
        ),
    ];
    final book = Book(
      bookUrl: _bookUrl,
      origin: kOrigin,
      originName: '範例書閣',
      name: mapBookName,
      author: '佚名',
      totalChapterNum: chapters,
      chapterIndex: at,
      charOffset: 300,
      durChapterTitle: toc[at].title,
      durChapterTime: DateTime(2026, 10, 15, 21).millisecondsSinceEpoch,
      isInBookshelf: true,
    );
    await getIt<BookDao>().upsertAll([book]);
    await getIt<ChapterDao>().insertChapters(toc);
    final store = ReaderChapterContentStore(
      chapterDao: getIt<ChapterDao>(),
      contentDao: getIt<ReaderChapterContentDao>(),
    );
    for (final chapter in toc) {
      if (chapter.isVolume || missing.contains(chapter.index)) continue;
      await store.saveRawContent(
        book: book,
        chapter: chapter,
        content: mapChapterText(chapter.index),
        saveChapterMetadata: false,
      );
    }
  });
  await pumpApp(tester);
  await openReader(tester, mapBookName);
}

/// 資料庫裡這本書看過、聽過的地方。
Future<List<ChapterTrace>> traceRows(WidgetTester tester) async => (await tester
    .runAsync(() => getIt<ChapterTraceDao>().getByBook(mapBookName, '佚名')))!;

/// 資料庫裡這本書的原處。
Future<ReturnPlace?> returnPlace(WidgetTester tester) async {
  ReturnPlace? place;
  await tester.runAsync(() async {
    place = await getIt<ChapterTraceDao>().returnPlaceOf(mapBookName, '佚名');
  });
  return place;
}

Finder get bookMap => find.bySemanticsLabel('讀過的地圖');

/// 讀地圖畫到螢幕上的圖形，不在產品程式另開測試入口。
TestRecordingCanvas mapPainting(WidgetTester tester) {
  final map = tester.renderObject<RenderCustomPaint>(
    find.descendant(
      of: bookMap,
      matching: find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.isComplex,
      ),
    ),
  );
  final canvas = TestRecordingCanvas();
  map.painter!.paint(canvas, map.size);
  return canvas;
}

/// 地圖現在的鏡頭：請地圖畫一次，讀它把畫布移到哪、縮成多大。
BookMapCamera mapCamera(WidgetTester tester) {
  final canvas = mapPainting(tester);
  List<Object?> args(Symbol name, int at) => canvas.invocations
      .where((call) => call.invocation.memberName == name)
      .elementAt(at)
      .invocation
      .positionalArguments;
  final [x as double, y as double] = args(#translate, 1);
  return BookMapCamera(Offset(-x, -y), args(#scale, 0).first! as double);
}

/// 地圖上畫出來的標示：目前位置的框、原處的書籤帶與標籤、各章的章名。
typedef MapMarks = ({RRect? frame, Rect? ribbon, Rect? tag, List<Rect> titles});

MapMarks mapMarks(WidgetTester tester) {
  final ink = BookMapInk.of(StylePalette.of(tester.element(bookMap)));
  RRect? frame;
  Rect? ribbon;
  Rect? tag;
  final texts = <Rect>[];
  for (final call in mapPainting(tester).invocations) {
    switch (call.invocation.positionalArguments) {
      case [final RRect shape, final Paint paint]
          when call.invocation.memberName == #drawRRect:
        // 框照大小畫得濃淡不同，只看是什麼色。
        final color = paint.color.withValues(alpha: 1).toARGB32();
        if (paint.style == PaintingStyle.stroke) {
          if (color == ink.label.toARGB32()) frame = shape;
        } else if (color == ink.home.toARGB32()) {
          ribbon = shape.outerRect;
        } else if (color == ink.tag.toARGB32()) {
          tag = shape.outerRect;
        }
      case [final ui.Paragraph text, final Offset at]
          when call.invocation.memberName == #drawParagraph:
        texts.add(at & Size(text.longestLine, text.height));
    }
  }
  return (
    frame: frame,
    ribbon: ribbon,
    tag: tag,
    titles: [
      for (final text in texts)
        if (!(tag?.contains(text.center) ?? false)) text,
    ],
  );
}

/// 兩指從相距 [from] 捏到相距 [to]，一幀走一步，放手。
Future<void> pinch(
  WidgetTester tester, {
  double from = 300,
  double to = 80,
  Offset center = const Offset(196, 420),
  Offset axis = const Offset(0, 1),
  int steps = 20,
  bool release = true,
}) async {
  final a = await tester.startGesture(center - axis * (from / 2), pointer: 91);
  final b = await tester.startGesture(center + axis * (from / 2), pointer: 92);
  await tester.pump(const Duration(milliseconds: 8));
  for (var i = 1; i <= steps; i++) {
    final span = from + (to - from) * i / steps;
    await a.moveTo(center - axis * (span / 2));
    await b.moveTo(center + axis * (span / 2));
    await tester.pump(const Duration(milliseconds: 8));
  }
  if (!release) {
    addTearDown(() async {
      await a.cancel();
      await b.cancel();
    });
    return;
  }
  await a.up();
  await b.up();
  await tester.pump(const Duration(milliseconds: 8));
}

/// 畫面上塗滿 [color] 的一塊（至少 6 邏輯像素見方）的位置；沒有時是 null。
Future<Offset?> findPainted(WidgetTester tester, Color color) async {
  final root = tester.renderObject(find.byType(View).first);
  RenderObject boundary = root;
  while (!boundary.isRepaintBoundary) {
    boundary = boundary.parent!;
  }
  final layer = boundary.debugLayer! as OffsetLayer;
  final ratio = tester.view.devicePixelRatio;
  return tester.runAsync<Offset?>(() async {
    final image = await layer.toImage(boundary.paintBounds);
    final width = image.width;
    final height = image.height;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    final argb = color.toARGB32();
    final wanted = (argb & 0xFFFFFF) << 8 | 0xFF;
    bool at(int x, int y) => data!.getUint32((y * width + x) * 4) == wanted;
    const block = 6;
    for (var y = 0; y + block < height; y++) {
      for (var x = 0; x + block < width; x++) {
        if (at(x, y) &&
            at(x + block, y) &&
            at(x, y + block) &&
            at(x + block, y + block)) {
          return Offset(x + block / 2, y + block / 2) / ratio;
        }
      }
    }
    return null;
  });
}
