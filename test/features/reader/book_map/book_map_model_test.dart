import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Paragraph, PictureRecorder;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/reading/chapter_trace.dart';
import 'package:night_reader/core/models/reading/text_ranges.dart';
import 'package:night_reader/features/reader/book_map/book_map_camera.dart';
import 'package:night_reader/features/reader/book_map/book_map_ink.dart';
import 'package:night_reader/features/reader/book_map/book_map_layout.dart';
import 'package:night_reader/features/reader/book_map/book_map_outline.dart';
import 'package:night_reader/features/reader/book_map/book_map_scene.dart';
import 'package:night_reader/features/reader/book_map/book_map_trace.dart';
import 'package:night_reader/shared/theme/app_layers.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

const _area = Size(353, 740);
const BookMapMetrics _metrics = (
  lineChars: 10,
  lineExtent: 30,
  paragraphGap: 15,
  indent: 2,
);

/// 原處的標籤能放的高度。
const _band = (top: 60.0, bottom: 720.0);

BookMapScene _sceneOf(
  BookMapLayout layout, {
  BookMapOutlines? outlines,
  TextScaler textScaler = TextScaler.noScaling,
  ({double top, double bottom}) band = _band,
}) => BookMapScene(
  layout: layout,
  outlines:
      outlines ??
      BookMapOutlines(
        metrics: _metrics,
        readStored: (_) async => null,
        onTextArrived: () {},
      ),
  ink: BookMapInk.of(AppStyle.paper.light),
  trace: BookMapTrace((_) => null),
  titleOf: (chapter) => '第 ${chapter + 1} 章',
  missingLabel: '未下載',
  textStyle: const TextStyle(fontSize: 13),
  textDirection: TextDirection.ltr,
  textScaler: textScaler,
  labelBand: band,
  fadesIn: false,
  inset: 12,
  lineExtent: 30,
);

void main() {
  test('同一章裡看過、聽過、以前看過的範圍各自分段，相同的接成一段', () {
    ChapterTrace row(TextRanges seen, TextRanges heard, TextRanges before) =>
        ChapterTrace(
          bookName: '夜航',
          bookAuthor: '某人',
          chapterUrl: 'https://a.test/3',
          textId: 't',
          chapterTitle: '第三章',
          chapterIndex: 3,
          textLength: 100,
          seen: seen,
          heard: heard,
          before: before,
        );
    final rows = {
      2: row(TextRanges([(0, 100)]), TextRanges.empty, TextRanges.empty),
      3: row(
        TextRanges([(0, 40)]),
        TextRanges([(40, 70)]),
        TextRanges([(20, 60)]),
      ),
    };
    final trace = BookMapTrace((chapter) => rows[chapter]);
    expect(trace.partsOf(0), [(from: 0.0, to: 1.0, marks: 0)]);
    expect(trace.partsOf(2), [(from: 0.0, to: 1.0, marks: BookMapMark.seen)]);
    expect(trace.partsOf(3), [
      (from: 0.0, to: .2, marks: BookMapMark.seen),
      (from: .2, to: .4, marks: BookMapMark.seen | BookMapMark.before),
      (from: .4, to: .6, marks: BookMapMark.heard | BookMapMark.before),
      (from: .6, to: .7, marks: BookMapMark.heard),
      (from: .7, to: 1.0, marks: 0),
    ]);
  });

  test('鏡頭從正文走到整本書，兩端都看得到的點在畫面上走直線', () {
    const screen = Size(400, 800);
    const near = BookMapCamera(Offset(3000, 9000), 1);
    const far = BookMapCamera(Offset(10000, 20000), .02);
    final path = [
      for (var i = 0; i <= 50; i++)
        BookMapCamera.lerp(
          near,
          far,
          i / 50,
        ).toScreen(const Offset(3000, 9000), screen),
    ];
    final end = path.last;
    for (final point in path) {
      final along = end - path.first;
      final off = point - path.first;
      expect((along.dx * off.dy - along.dy * off.dx).abs(), lessThan(.01));
      expect(off.distance, lessThanOrEqualTo(along.distance + .01));
    }
    final back = far.toWorld(far.toScreen(const Offset(5, 7), screen), screen);
    expect((back - const Offset(5, 7)).distance, lessThan(1e-6));
  });

  for (final count in [1, 2, 37, 64, 123, 800, 3200]) {
    test('$count 章不重疊、塞得進畫面，範圍查詢與逐章比對相同', () {
      final random = math.Random(count);
      final heights = Float64List.fromList([
        for (var i = 0; i < count; i++) 200 + random.nextDouble() * 5000,
      ]);
      final layout = BookMapLayout.arrange(
        heights: heights,
        chapterWidth: 393,
        area: _area,
      );
      expect(layout.length, count);
      final book = Offset.zero & layout.size;
      for (var i = 0; i < count; i++) {
        final rect = layout.rectOf(i);
        expect(rect.width, moreOrLessEquals(393, epsilon: 1e-6));
        expect(rect.left, greaterThanOrEqualTo(-1e-6));
        expect(rect.top, greaterThanOrEqualTo(-1e-6));
        expect(rect.right, lessThanOrEqualTo(book.right + 1e-6));
        expect(rect.bottom, lessThanOrEqualTo(book.bottom + 1e-6));
        if (i > 0) {
          expect(rect.overlaps(layout.rectOf(i - 1)), isFalse);
        }
      }
      if (count >= 800) {
        final fill =
            math.min(_area.width / book.width, _area.height / book.height) /
            math.max(_area.width / book.width, _area.height / book.height);
        expect(fill, greaterThan(.75), reason: '整本攤開時兩邊留白太多');
      }
      for (var round = 0; round < 40; round++) {
        final view = Rect.fromCenter(
          center: Offset(
            random.nextDouble() * book.width,
            random.nextDouble() * book.height,
          ),
          width: 400 + random.nextDouble() * 4000,
          height: 800 + random.nextDouble() * 8000,
        );
        final expected = [
          for (var i = 0; i < count; i++)
            if (view.overlaps(layout.rectOf(i))) i,
        ];
        expect(layout.chaptersIn(view, limit: count), containsAll(expected));
        if (expected.length > 1) {
          expect(layout.chaptersIn(view, limit: expected.length - 1), isNull);
        }
      }
      final spot = layout.nearest(layout.pointOf(count - 1, .3));
      expect(spot.chapter, count - 1);
      expect(spot.fraction, closeTo(.3, 1e-6));
    });
  }

  test('每十章空一格，一排是十的倍數；四十章起五章一組，更少不分組', () {
    for (final (count, group) in [
      (30, 0),
      (39, 0),
      (40, 5),
      (64, 5),
      (119, 5),
      (120, 10),
      (123, 10),
      (800, 10),
      (3200, 10),
    ]) {
      final layout = BookMapLayout.arrange(
        heights: Float64List(count)..fillRange(0, count, 1500),
        chapterWidth: 393,
        area: _area,
      );
      var columns = 1;
      while (columns < count && layout.rectOf(columns).top == 0) {
        columns++;
      }
      double gapBefore(int chapter) =>
          layout.rectOf(chapter).left - layout.rectOf(chapter - 1).right;
      final between = gapBefore(1);
      for (var i = 1; i < columns; i++) {
        expect(
          gapBefore(i),
          group > 0 && i % group == 0
              ? greaterThan(between * 1.5)
              : moreOrLessEquals(between, epsilon: 1e-6),
          reason: '$count 章的第 ${i + 1} 欄',
        );
      }
      if (group > 0) expect(columns % group, 0, reason: '$count 章');
    }
  });

  test('只有章名或插圖的章節沒有文字線條，放大時也能畫完', () {
    final outlines = BookMapOutlines(
      metrics: _metrics,
      readStored: (_) async => null,
      onTextArrived: () {},
    )..add(0, const []);
    final layout = BookMapLayout.arrange(
      heights: Float64List.fromList([200]),
      chapterWidth: 350,
      area: _area,
    );
    final scene = _sceneOf(layout, outlines: outlines);
    addTearDown(scene.dispose);
    final recorder = PictureRecorder();
    scene.paint(
      Canvas(recorder),
      _area,
      BookMapCamera(layout.size.center(Offset.zero), 1),
      titled: true,
    );
    recorder.endRecording().dispose();
  });

  test('拖到哪、縮放多少，原處的標籤都指著看得到的那一章；看不到就收掉', () {
    final layout = BookMapLayout.arrange(
      heights: Float64List(300)..fillRange(0, 300, 1500),
      chapterWidth: 393,
      area: _area,
    );
    final scene = _sceneOf(layout);
    addTearDown(scene.dispose);
    const label = '原本在讀：第 146 章';
    final tagColor = BookMapInk.of(AppStyle.paper.light).tag;
    final random = math.Random(5);
    var hidden = 0;
    var placed = 0;
    for (var round = 0; round < 400; round++) {
      final home = (chapter: round < 20 ? round * 15 : 145, fraction: .3);
      final cell = layout.rectOf(home.chapter);
      final zoom = .03 * math.pow(4, random.nextDouble());
      final camera = BookMapCamera(
        cell.center +
            Offset(
              (random.nextDouble() - .5) * _area.width * 1.6 / zoom,
              (random.nextDouble() - .5) * _area.height * 1.6 / zoom,
            ),
        zoom,
      );
      final canvas = TestRecordingCanvas();
      final current = scene.sheetOf(
        Rect.fromCenter(
          center: layout.pointOf(151, .4),
          width: 393,
          height: 852,
        ),
        camera,
        _area,
      );
      scene.paintPlaces(
        canvas,
        _area,
        camera,
        current: current,
        drawCurrent: true,
        home: home,
        homeLabel: label,
        opacity: 1,
      );
      final tags = [
        for (final call in canvas.invocations)
          if (call.invocation.memberName == #drawRRect)
            if (call.invocation.positionalArguments
                case [final RRect shape, final Paint paint]
                when paint.color.toARGB32() == tagColor.toARGB32())
              shape.outerRect,
      ];
      final seen = Rect.fromPoints(
        camera.toScreen(cell.topLeft, _area),
        camera.toScreen(cell.bottomRight, _area),
      );
      final inView = seen.overlaps(
        Rect.fromLTRB(0, _band.top, _area.width, _band.bottom),
      );
      if (tags.isEmpty) {
        hidden++;
        continue;
      }
      placed++;
      final tag = tags.single;
      expect(inView, isTrue, reason: '$round：那一章不在畫面裡');
      expect(tag.top, greaterThanOrEqualTo(_band.top));
      expect(tag.bottom, lessThanOrEqualTo(_band.bottom));
      expect(tag.left, greaterThanOrEqualTo(0));
      expect(tag.right, lessThanOrEqualTo(_area.width));
      expect(tag.overlaps(seen), isFalse, reason: '$round：蓋住原處');
      expect(tag.overlaps(current.outerRect), isFalse, reason: '$round：蓋住目前位置');
      expect(
        scene.placeAt(
          tag.center,
          _area,
          camera,
          current: current,
          home: home,
          homeLabel: label,
        ),
        BookMapPlace.home,
      );
      expect(tag.left - 8, lessThanOrEqualTo(seen.left), reason: '$round');
      expect(tag.right, greaterThan(seen.left), reason: '$round');
    }
    expect(hidden, greaterThan(50));
    expect(placed, greaterThan(50));
  });

  test('原處跟目前是同一章或相鄰章，點書籤帶回原處，點小框仍回現在這一頁', () {
    final layout = BookMapLayout.arrange(
      heights: Float64List(300)..fillRange(0, 300, 1800),
      chapterWidth: 393,
      area: _area,
    );
    final scene = _sceneOf(layout);
    addTearDown(scene.dispose);
    const home = (chapter: 145, fraction: .1);
    const label = '原本在讀：第 146 章';
    final camera = BookMapCamera(layout.rectOf(home.chapter).center, .047);
    final ink = BookMapInk.of(AppStyle.paper.light);
    for (final chapter in [home.chapter, home.chapter + 1]) {
      final current = scene.sheetOf(
        Rect.fromCenter(
          center: layout.pointOf(chapter, .7),
          width: 393,
          height: 852,
        ),
        camera,
        _area,
      );
      final canvas = TestRecordingCanvas();
      scene.paintPlaces(
        canvas,
        _area,
        camera,
        current: current,
        drawCurrent: true,
        home: home,
        homeLabel: label,
        opacity: 1,
      );
      final ribbon =
          canvas.invocations
                  .where((call) => call.invocation.memberName == #drawRRect)
                  .map((call) => call.invocation.positionalArguments)
                  .singleWhere(
                    (args) =>
                        (args[1] as Paint).color.toARGB32() ==
                        ink.home.toARGB32(),
                  )
                  .first
              as RRect;
      BookMapPlace? hits(Offset at) => scene.placeAt(
        at,
        _area,
        camera,
        current: current,
        home: home,
        homeLabel: label,
      );
      expect(hits(ribbon.center), BookMapPlace.home);
      expect(hits(current.center), BookMapPlace.here);
    }
  });

  for (final (name, screen, area, height) in [
    ('直放', const Size(393, 852), const Size(353, 692), 4500.0),
    ('橫放', const Size(852, 393), const Size(812, 233), 1200.0),
  ]) {
    test('$name一路放大，標籤在章名出現前淡掉，點任何章名都不會回原處', () {
      final band = (top: 88.0, bottom: screen.height - 36);
      final layout = BookMapLayout.arrange(
        heights: Float64List(200)..fillRange(0, 200, height),
        chapterWidth: screen.width,
        area: area,
      );
      final scene = _sceneOf(layout, band: band);
      addTearDown(scene.dispose);
      const home = (chapter: 80, fraction: .1);
      const label = '原本在讀：第 81 章';
      final ink = BookMapInk.of(AppStyle.paper.light);
      const current = RRect.zero;
      final faded = <double>[];
      var titled = 0;
      for (var zoom = .04; zoom < .4; zoom *= 1.01) {
        // 原處那一章的上緣留在畫面中間，標籤與下一排都放得下。
        final camera = BookMapCamera(
          layout.rectOf(home.chapter).topCenter + Offset(0, 20 / zoom),
          zoom,
        );
        scene.wantTitles(camera, screen);
        while (scene.prepare()) {}
        final map = TestRecordingCanvas();
        scene.paint(map, screen, camera, titled: true);
        final titles = [
          for (final call in map.invocations)
            if (call.invocation.memberName == #drawParagraph)
              if (call.invocation.positionalArguments case [
                final Paragraph text,
                final Offset at,
              ])
                at & Size(text.longestLine, text.height),
        ];
        final marks = TestRecordingCanvas();
        scene.paintPlaces(
          marks,
          screen,
          camera,
          current: current,
          drawCurrent: false,
          home: home,
          homeLabel: label,
          opacity: 1,
        );
        final tagged = marks.invocations.any(
          (call) =>
              call.invocation.memberName == #drawRRect &&
              (call.invocation.positionalArguments[1] as Paint).color
                      .toARGB32() ==
                  ink.tag.toARGB32(),
        );
        for (final call in marks.invocations) {
          if (call.invocation.memberName != #saveLayer) continue;
          faded.add((call.invocation.positionalArguments[1] as Paint).color.a);
        }
        if (titles.isEmpty) {
          expect(titled, 0, reason: '放大到 $zoom 時章名又不見了');
          continue;
        }
        titled++;
        expect(tagged, isFalse, reason: '放大到 $zoom 時標籤還在');
        for (final title in titles) {
          final center = title.center;
          expect(
            scene.placeAt(
              center,
              screen,
              camera,
              current: current,
              home: home,
              homeLabel: label,
            ),
            isNull,
            reason: '放大到 $zoom 時點章名回到原處',
          );
          final spot = scene.spotAt(center, screen, camera);
          expect(spot.fraction, 0);
          expect(
            camera.toScreen(layout.rectOf(spot.chapter).topLeft, screen).dy,
            greaterThan(title.bottom),
          );
        }
      }
      expect(titled, greaterThan(20));
      expect(faded.length, greaterThan(3), reason: '標籤慢慢淡掉，不是突然不見');
      for (var i = 1; i < faded.length; i++) {
        expect(faded[i], lessThanOrEqualTo(faded[i - 1] + 1e-6));
      }
    });
  }

  test('點在小框和書籤帶之間的空白，回到比較近的那一個', () {
    final layout = BookMapLayout.arrange(
      heights: Float64List(800)..fillRange(0, 800, 4500),
      chapterWidth: 393,
      area: _area,
    );
    final scene = _sceneOf(layout);
    addTearDown(scene.dispose);
    const home = (chapter: 300, fraction: .1);
    final camera = BookMapCamera(layout.rectOf(home.chapter).center, .02);
    final canvas = TestRecordingCanvas();
    scene.paintPlaces(
      canvas,
      _area,
      camera,
      current: RRect.zero,
      drawCurrent: false,
      home: home,
      homeLabel: '原本在讀：第 301 章',
      opacity: 1,
    );
    final homeColor = BookMapInk.of(AppStyle.paper.light).home.toARGB32();
    final band = canvas.invocations
        .where((call) => call.invocation.memberName == #drawRRect)
        .map((call) => call.invocation.positionalArguments)
        .where((args) => (args[1] as Paint).color.toARGB32() == homeColor)
        .map((args) => (args[0] as RRect).outerRect)
        .single;
    final current = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: band.center + const Offset(28, 0),
        width: 13,
        height: 20,
      ),
      const Radius.circular(4),
    );
    BookMapPlace? at(double dx) => scene.placeAt(
      Offset(band.right + dx, band.center.dy),
      _area,
      camera,
      current: current,
      home: home,
      homeLabel: '原本在讀：第 301 章',
    );
    final gap = current.left - band.right;
    expect(at(gap * .3), BookMapPlace.home);
    expect(at(gap * .7), BookMapPlace.here);
    expect(at(gap + 6), BookMapPlace.here);
    expect(at(gap + 13 + 10), BookMapPlace.here, reason: '小框旁邊也算點中');
    expect(at(gap + 13 + 40), isNull);
  });

  test('短章已經捲出畫面，留在畫面裡的行間空白不畫標籤也不攔下點擊', () {
    final heights = Float64List(200)..fillRange(0, 200, 1800);
    heights[80] = 120;
    final layout = BookMapLayout.arrange(
      heights: heights,
      chapterWidth: 393,
      area: _area,
    );
    final scene = _sceneOf(layout);
    addTearDown(scene.dispose);
    const home = (chapter: 80, fraction: .3);
    const label = '原本在讀：第 81 章';
    const zoom = .1;
    final camera = BookMapCamera(
      layout.rectOf(home.chapter).bottomCenter + const Offset(0, 380) / zoom,
      zoom,
    );
    final canvas = TestRecordingCanvas();
    const current = RRect.zero;
    scene.paintPlaces(
      canvas,
      _area,
      camera,
      current: current,
      drawCurrent: false,
      home: home,
      homeLabel: label,
      opacity: 1,
    );
    expect(
      canvas.invocations.where(
        (c) => c.invocation.memberName == #drawParagraph,
      ),
      isEmpty,
    );
    expect(
      scene.placeAt(
        const Offset(153, 110),
        _area,
        camera,
        current: current,
        home: home,
        homeLabel: label,
      ),
      isNull,
    );
  });

  for (final scale in [1.0, 2.0, 2.4]) {
    test('字級 $scale 倍時，章名寫在章的上方，不壓到任何一章', () {
      final layout = BookMapLayout.arrange(
        heights: Float64List(40)..fillRange(0, 40, 1200),
        chapterWidth: 393,
        area: _area,
      );
      final scene = _sceneOf(layout, textScaler: TextScaler.linear(scale));
      addTearDown(scene.dispose);
      var written = 0;
      final chapter = layout.rectOf(17);
      // 大字放得下時，章首可能已經捲到畫面外。再把章首移到中央。
      for (final focus in [chapter.center, chapter.topCenter]) {
        for (var zoom = .1; zoom < 1; zoom *= 1.08) {
          final camera = BookMapCamera(focus, zoom);
          scene.wantTitles(camera, _area);
          while (scene.prepare()) {}
          final canvas = TestRecordingCanvas();
          scene.paint(canvas, _area, camera, titled: true);
          for (final call in canvas.invocations) {
            if (call.invocation.memberName != #drawParagraph) continue;
            final [paragraph as Paragraph, at as Offset] =
                call.invocation.positionalArguments;
            written++;
            final title = at & Size(paragraph.longestLine, paragraph.height);
            expect(title.left, greaterThanOrEqualTo(0));
            expect(title.right, lessThanOrEqualTo(_area.width));
            expect(title.top, greaterThanOrEqualTo(_band.top));
            expect(title.bottom, lessThanOrEqualTo(_band.bottom));
            for (var i = 0; i < layout.length; i++) {
              final rect = layout.rectOf(i);
              expect(
                title.overlaps(
                  Rect.fromPoints(
                    camera.toScreen(rect.topLeft, _area),
                    camera.toScreen(rect.bottomRight, _area),
                  ),
                ),
                isFalse,
                reason: '放大到 $zoom 時章名壓到第 ${i + 1} 章',
              );
            }
          }
        }
      }
      expect(written, greaterThan(0));
    });
  }

  test('每種風格、深淺、對比與夜間配色，按鈕與標籤上的字對底至少 4.5', () {
    for (final style in AppStyle.values) {
      for (final brightness in Brightness.values) {
        for (final pureBlack in [true, false]) {
          for (final contrast in AppContrast.values) {
            for (final ReaderTextStyle? text in [
              null,
              ...AppStyle.values,
              if (brightness == Brightness.dark) ...NightTextStyle.values,
            ]) {
              final ink = BookMapInk.of(
                StylePalette.ofTheme(
                  buildAppTheme(
                    style,
                    brightness,
                    textStyle: text,
                    pureBlack: pureBlack,
                    contrast: contrast,
                  ),
                ),
              );
              for (final (name, ground) in [
                ('按鈕', ink.quiet),
                ('標籤', ink.tag),
              ]) {
                expect(
                  AppLayers.contrastRatio(ink.label, ground),
                  greaterThanOrEqualTo(4.5),
                  reason:
                      '$name・${style.label}・${brightness.name}・'
                      '純黑 $pureBlack・${contrast.label}・正文 $text',
                );
              }
            }
          }
        }
      }
    }
  });

  test('段落輪廓照字數切行，縮排與最後一行的長短都留著', () {
    final outline = BookMapOutline.fromParagraphs([
      '一' * 18,
      '',
      '二' * 3,
    ], _metrics);
    expect(outline.lineCount, 3);
    expect(outline.textLength, 21);
    expect(outline.leftOf(0), closeTo(.2, 1e-6));
    expect(outline.rightOf(0), 1);
    expect(outline.leftOf(1), 0);
    expect(outline.rightOf(1), 1);
    expect(outline.rightOf(2), closeTo(.5, 1e-6));
    expect(
      (outline.topOf(2) - outline.topOf(1)) * outline.height,
      closeTo(45, 1e-3),
    );
  });

  test('輪廓由近到遠讀，沒有正文的不重讀，留著的章數有上限', () async {
    final reads = <int>[];
    var arrivals = 0;
    final outlines = BookMapOutlines(
      metrics: _metrics,
      readStored: (chapter) async {
        reads.add(chapter);
        return chapter == 1 ? null : '第 $chapter 章\n一段字';
      },
      onTextArrived: () => arrivals++,
    );
    addTearDown(outlines.dispose);
    outlines.want([0, 1, 2]);
    await pumpEventQueue();
    outlines.want([0, 1, 2]);
    await pumpEventQueue();
    expect(reads, [0, 1, 2]);
    expect(arrivals, 2);
    while (outlines.prepare() != null) {}
    expect(outlines[0], isNotNull);
    expect(outlines[1], isNull);

    // 鏡頭動起來：讀到一半的讀完，後面的等停住才開始。
    reads.clear();
    outlines
      ..want([5, 6, 7, 8, 9])
      ..hold();
    await pumpEventQueue();
    expect(reads.length, lessThan(5));
    outlines.want([5, 6, 7, 8, 9]);
    await pumpEventQueue();
    expect(reads, [5, 6, 7, 8, 9]);

    for (var start = 10; start < 200; start += 10) {
      outlines.want([for (var i = 0; i < 10; i++) start + i]);
      await pumpEventQueue();
      while (outlines.prepare() != null) {}
    }
    final kept = [
      for (var i = 0; i < 200; i++)
        if (outlines[i] != null) i,
    ];
    expect(kept, hasLength(48));
    expect(kept, containsAll([for (var i = 190; i < 200; i++) i]));
  });
}
