import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/features/reader/book_map/book_map_camera.dart';
import 'package:night_reader/features/reader/book_map/book_map_ink.dart';
import 'package:night_reader/features/reader/book_map/book_map_layout.dart';
import 'package:night_reader/features/reader/book_map/book_map_outline.dart';
import 'package:night_reader/features/reader/book_map/book_map_trace.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 地圖上的一個地方：第幾章、章內比例。
typedef BookMapSpot = ({int chapter, double fraction});

/// 地圖上標出來、點了會回去的兩個地方：目前位置與跳走前的原處。
enum BookMapPlace { here, home }

/// 書籤帶和那一章在螢幕上的位置。
typedef _Ribbon = ({Rect band, Rect chapter});

/// 一個章名寫在哪裡、看得多清楚。[shown] 是零或負的還沒出現，離出現還有多遠。
typedef _Title = ({int chapter, TextPainter label, Offset at, double shown});

/// 打開一次地圖要畫的東西。
///
/// 整本書分成固定的 [_tileCount] 塊，每塊的形狀先算好交給繪圖端，縮放途中
/// 每一幀只換鏡頭，不重新算每一章；畫面上剩下不多的章時才逐章畫，附近的章
/// 再換成段落輪廓。形狀由 [prepare] 在每一幀剩下的時間裡一次做一小份。
final class BookMapScene {
  BookMapScene({
    required this.layout,
    required this.outlines,
    required this._trace,
    required this._titleOf,
    required this._missingLabel,
    required this._textStyle,
    required this._textDirection,
    required this._textScaler,
    required this._ink,
    required this._inset,
    required this._lineExtent,
    required this._labelBand,
    required this._fadesIn,
  });

  /// 再多章，每一幀也只畫這麼多塊。
  static const int _tileCount = 16;

  /// 畫面上不超過這麼多章才逐章畫。
  static const int _maxChapters = 160;

  /// 只替離落點最近的這麼多章補段落輪廓。
  static const int _outlinedChapters = 24;

  /// 段落線條留著這麼多章，超過就丟掉畫面外的。
  static const int _maxLines = 64;

  /// 一次最多寫幾個章名。
  static const int _maxTitles = 12;

  /// 原處的標籤最寬多少，系統字級放大時跟著變寬。
  static const double _homeWidth = 220;

  /// 做一份形狀最多算幾章。
  static const int _chaptersPerSlice = 40;

  final BookMapLayout layout;
  final BookMapOutlines outlines;
  BookMapTrace _trace;
  final String Function(int chapter) _titleOf;

  /// 接在章名後面：這一章還沒下載。
  final String _missingLabel;
  final TextStyle _textStyle;
  final TextDirection _textDirection;
  final TextScaler _textScaler;
  final double _lineExtent;

  /// 原處的標籤只放在這兩個高度之間：上緣讓給按鈕，下緣讓給手勢列。
  final ({double top, double bottom}) _labelBand;

  /// 剛讀出來的段落輪廓淡入，不突然冒出來；系統關閉動畫時直接出現。
  final bool _fadesIn;

  /// 正文左右邊距：章的底色只塗到字寬。
  final double _inset;
  BookMapInk _ink;

  /// 手機裡有正文的章；還不知道時是 null，那時不畫整本。
  List<bool>? _stored;

  final List<ui.Vertices?> _tiles = List.filled(_tileCount, null);
  int _buildingTile = 0;
  int _nextChapter = 0;
  late _Shapes _shapes = _tileShapes();

  final Map<int, ui.Vertices> _lines = {};
  final Map<String, TextPainter> _labels = {};

  /// 看得到、還沒排好字的章名。
  List<int> _untitled = const [];

  bool get hasWork =>
      outlines.hasWork ||
      _untitled.isNotEmpty ||
      (_stored != null && _buildingTile < _tileCount);

  /// 整本的形狀都做好了。
  bool get wholeBookReady => _buildingTile >= _tileCount;

  set stored(List<bool> value) {
    _stored = value;
    _restartTiles();
  }

  /// 換了介面風格或深淺：形狀裡帶著顏色，全部重做。
  set ink(BookMapInk value) {
    if (value == _ink) return;
    _ink = value;
    _redraw();
    _clearLabels();
  }

  /// 讀過的紀錄讀出來了，或按了重刷。
  set trace(BookMapTrace value) {
    _trace = value;
    _redraw();
  }

  void _redraw() {
    _restartTiles();
    for (final vertices in _lines.values) {
      vertices.dispose();
    }
    _lines.clear();
  }

  void _restartTiles() {
    for (var i = 0; i < _tileCount; i++) {
      _tiles[i]?.dispose();
      _tiles[i] = null;
    }
    _buildingTile = 0;
    _nextChapter = 0;
    _shapes = _tileShapes();
  }

  /// 做一小份形狀；沒有事做時傳回 false。先做附近的段落輪廓。
  bool prepare() {
    final outlined = outlines.prepare();
    if (outlined != null) {
      // 線條也在這裡做好，畫到它的那一幀只要交出去。
      _linesOf(outlined, outlines[outlined]!);
      if (_fadesIn) _appeared[outlined] = _now;
      return true;
    }
    if (_untitled.isNotEmpty) {
      _titleLabel(_untitled.removeLast());
      return true;
    }
    if (_stored == null || _buildingTile >= _tileCount) return false;
    final end = layout.length * (_buildingTile + 1) ~/ _tileCount;
    final stop = math.min(end, _nextChapter + _chaptersPerSlice);
    for (; _nextChapter < stop; _nextChapter++) {
      _addBlock(_shapes, _nextChapter, _inkWidth * _round);
    }
    if (_nextChapter >= end) {
      _tiles[_buildingTile++] = _shapes.build();
      _shapes = _tileShapes();
    }
    return true;
  }

  /// 圓角照章寬的比例，螢幕上最多 [_roundMost]，放大後不會變成膠囊。
  static const double _round = .3;
  static const double _roundMost = 6;

  late final double _inkWidth = layout.rectOf(0).width - _inset * 2;

  /// 還在淡入的段落輪廓，與它們開始出現的時間。
  final Map<int, Duration> _appeared = {};

  /// 有輪廓在淡入，要接著重畫。
  bool get fading => _appeared.isNotEmpty;

  static Duration get _now =>
      SchedulerBinding.instance.currentSystemFrameTimeStamp;

  /// 段落輪廓淡入到哪（0 到 1）。
  double _presence(int chapter) {
    final since = _appeared[chapter];
    if (since == null) return 1;
    final share = (_now - since).inMicroseconds / AppMotion.fade.inMicroseconds;
    return AppMotion.fadeCurve.transform(share.clamp(0.0, 1.0));
  }

  /// 整本攤開時的形狀：幾千章的一章只有兩三點寬，圓角切一刀就夠。
  _Shapes _tileShapes() => _Shapes(layout.length > 1000 ? 1 : 2);

  bool _isStored(int chapter) => _stored?[chapter] ?? true;

  Rect _inkRectOf(int chapter) {
    final rect = layout.rectOf(chapter);
    return Rect.fromLTRB(
      rect.left + _inset,
      rect.top,
      rect.right - _inset,
      rect.bottom,
    );
  }

  /// 一章的底色，照讀過的樣子分段，頭尾是圓角。還沒下載的更淡一階。
  void _addBlock(_Shapes shapes, int chapter, double radius) {
    final rect = _inkRectOf(chapter);
    final stored = _isStored(chapter);
    for (final part in _trace.partsOf(chapter)) {
      final top = rect.top + rect.height * part.from;
      final bottom = rect.top + rect.height * part.to;
      final color = !stored && part.marks == 0
          ? _ink.missing
          : _ink.fillOf(part.marks);
      shapes.addBar(rect, radius, color, top: top, bottom: bottom);
      if (BookMapInk.showsHeardBeside(part.marks)) {
        shapes.addBar(
          rect,
          radius,
          _ink.heard,
          top: top,
          bottom: bottom,
          from: rect.right - rect.width * .34,
        );
      }
    }
  }

  ui.Vertices _linesOf(int chapter, BookMapOutline outline) =>
      _lines.putIfAbsent(chapter, () {
        final rect = _inkRectOf(chapter);
        final shapes = _Shapes(2)..reserve(outline.lineCount);
        final parts = _trace.partsOf(chapter);
        final thickness = outline.lineShare * rect.height * .38;
        void line(double left, double top, double right, Color color) =>
            shapes.addBar(
              Rect.fromLTRB(left, top, right, top + thickness),
              thickness / 2,
              color,
            );
        var part = 0;
        for (var i = 0; i < outline.lineCount; i++) {
          final share = outline.topOf(i);
          while (part + 1 < parts.length && parts[part].to <= share) {
            part++;
          }
          final top =
              rect.top + (share + outline.lineShare * .31) * rect.height;
          final marks = parts[part].marks;
          final left = rect.left + rect.width * outline.leftOf(i);
          final right = rect.left + rect.width * outline.rightOf(i);
          line(left, top, right, _ink.fillOf(marks));
          if (BookMapInk.showsHeardBeside(marks)) {
            final split = rect.left + rect.width * .66;
            if (right > split) {
              line(math.max(left, split), top, right, _ink.heard);
            }
          }
        }
        return shapes.build()!;
      });

  /// 鏡頭停在 [camera] 時，落點附近要有輪廓的章，由近到遠；離得還遠時是空的。
  List<int> chaptersToOutline(BookMapCamera camera, Size screen) {
    if (_lineExtent * camera.zoom < .8) return const [];
    final visible = layout.chaptersIn(
      camera.viewOf(screen),
      limit: _maxChapters,
    );
    if (visible == null) return const [];
    double distance(int chapter) =>
        (layout.rectOf(chapter).center - camera.center).distanceSquared;
    visible.sort((a, b) => distance(a).compareTo(distance(b)));
    return visible.take(_outlinedChapters).toList();
  }

  /// [titled]：章名寫不寫；從正文縮出去的途中一閃而過，先不寫。
  void paint(
    Canvas canvas,
    Size screen,
    BookMapCamera camera, {
    required bool titled,
  }) {
    canvas.drawColor(_ink.paper, BlendMode.src);
    final visible = layout.chaptersIn(
      camera.viewOf(screen),
      limit: _maxChapters,
    );
    canvas
      ..save()
      ..translate(screen.width / 2, screen.height / 2)
      ..scale(camera.zoom)
      ..translate(-camera.center.dx, -camera.center.dy);
    if (visible == null) {
      final paint = Paint();
      for (final tile in _tiles) {
        if (tile != null) canvas.drawVertices(tile, BlendMode.dst, paint);
      }
    } else {
      _paintChapters(canvas, visible, camera.zoom);
    }
    canvas.restore();
    if (titled) _paintTitles(canvas, screen, camera);
    _appeared.removeWhere((chapter, _) => _presence(chapter) >= 1);
  }

  /// [zoom] 在 [far] 到 [near] 之間走到哪（0 到 1），照倍率算。
  static double _between(double zoom, double far, double near) =>
      (math.log(zoom / far) / math.log(near / far)).clamp(0.0, 1.0);

  void _paintChapters(Canvas canvas, List<int> visible, double zoom) {
    // 一行在畫面上不到 1.2 時看不出是字，照底色畫；到 3 時全換成段落輪廓。
    final close = ((_lineExtent * zoom - 1.2) / 1.8).clamp(0.0, 1.0);
    // 越縮越濃：貼近正文時線條和一行字差不多深淺，縮小時墨慢慢沉下來。
    final strength = ui.lerpDouble(1, .42, _between(zoom, .1, .55))!;
    // 還沒有輪廓的章，放大後看不出裡面有什麼，淡回紙的顏色，不變成一大塊。
    final bare =
        ui.lerpDouble(1, .3, _between(zoom, .06, .3))! *
        (1 - _between(zoom, .3, .95));
    final radius = math.min(_inkWidth * _round, _roundMost / zoom);
    // 圓角在畫面上夠大時多切幾段，看不出折線。
    final corner = radius * zoom > 2 ? 5 : 2;
    final blocks = _Shapes(corner);
    final fadingBlocks = _Shapes(corner);
    void draw(ui.Vertices vertices, double opacity) => canvas.drawVertices(
      vertices,
      BlendMode.dst,
      Paint()..color = Color.fromRGBO(255, 255, 255, opacity),
    );
    void drawBlocks(_Shapes shapes, double opacity) {
      if (opacity <= 0) return;
      final vertices = shapes.build();
      if (vertices == null) return;
      draw(vertices, opacity);
      vertices.dispose();
    }

    final outlined = <(int, double)>[];
    for (final chapter in visible) {
      if (close <= 0 || outlines[chapter] == null) {
        // 剛離開正文時底色全淡掉了，看不見的不算。
        if (bare > 0) _addBlock(blocks, chapter, radius);
        continue;
      }
      final presence = _presence(chapter);
      outlined.add((chapter, presence));
      if (presence >= 1) {
        if (close < 1) _addBlock(fadingBlocks, chapter, radius);
      } else {
        // 輪廓淡入多少，底色就讓開多少。
        final own = _Shapes(corner);
        _addBlock(own, chapter, radius);
        drawBlocks(own, ui.lerpDouble(bare, 1 - close, presence)!);
      }
    }
    drawBlocks(blocks, bare);
    drawBlocks(fadingBlocks, 1 - close);
    for (final (chapter, presence) in outlined) {
      draw(_linesOf(chapter, outlines[chapter]!), close * strength * presence);
    }
    if (_lines.length > _maxLines) _dropFarLines(visible);
  }

  void _dropFarLines(List<int> visible) {
    final kept = visible.toSet();
    _lines.removeWhere((chapter, vertices) {
      if (kept.contains(chapter)) return false;
      vertices.dispose();
      return true;
    });
  }

  /// 鏡頭停在 [camera] 時要寫章名、還沒排好字的章，交給 [prepare]。
  void wantTitles(BookMapCamera camera, Size screen) {
    _untitled = [
      for (final chapter in _titled(screen, camera))
        if (!_labels.containsKey(_titleKey(chapter))) chapter,
    ];
  }

  /// 章在畫面上夠寬時，上緣看得到的那幾章寫章名。
  Iterable<int> _titled(Size screen, BookMapCamera camera) {
    if (_inkWidth * camera.zoom <= _leastTitled - _titleFade) return const [];
    final visible = layout.chaptersIn(camera.viewOf(screen), limit: 60);
    if (visible == null) return const [];
    return visible
        .where((chapter) {
          final top = camera.toScreen(layout.rectOf(chapter).topLeft, screen);
          return top.dy > _labelBand.top && top.dy <= screen.height;
        })
        .take(_maxTitles);
  }

  /// 章在畫面上不到這麼寬就不寫章名。
  static const double _leastTitled = 72;

  /// 比剛好寫得下再寬這麼多，章名才完全浮現；原處的標籤在差這麼多時開始讓開。
  static const double _titleFade = 24;

  /// 章名與底下那一章隔多遠。
  static const double _titleGap = 6;

  /// 章名站在排與排之間的空白裡：這一章夠寬、空白也夠高才寫得下。小於零是還
  /// 差多少。
  double _titleRoom(double zoom, Size label) {
    final width = _inkWidth * zoom - math.max(label.width, _leastTitled);
    final height = layout.rowGap * zoom - label.height - _titleGap;
    return math.min(width / _titleFade, height / 8);
  }

  String _titleKey(int chapter) => 'title $chapter ${_isStored(chapter)}';

  TextPainter _titleLabel(int chapter) => _label(
    _isStored(chapter)
        ? _titleOf(chapter)
        : '${_titleOf(chapter)}　$_missingLabel',
    key: _titleKey(chapter),
    color: _ink.label,
    maxWidth: _inkWidth,
  );

  /// 鏡頭停在 [camera] 時的章名，連同再近一點就會出現的。寫章名、收掉原處的
  /// 標籤與判斷點在哪裡都看這一份。
  Iterable<_Title> _titlesIn(Size screen, BookMapCamera camera) sync* {
    for (final chapter in _titled(screen, camera)) {
      // 排字留給 [prepare]，這一幀還沒好的下一幀再寫。
      final label = _labels[_titleKey(chapter)];
      if (label == null || label.didExceedMaxLines) continue;
      final at =
          camera.toScreen(_inkRectOf(chapter).topLeft, screen) -
          Offset(0, label.height + _titleGap);
      if (at.dx < 0 ||
          at.dx + label.width > screen.width ||
          at.dy < _labelBand.top ||
          at.dy + label.height > _labelBand.bottom) {
        continue;
      }
      yield (
        chapter: chapter,
        label: label,
        at: at,
        shown: math.min(_titleRoom(camera.zoom, label.size), 1),
      );
    }
  }

  void _paintTitles(Canvas canvas, Size screen, BookMapCamera camera) {
    for (final (chapter: _, :label, :at, :shown) in _titlesIn(screen, camera)) {
      if (shown <= 0) continue;
      label.paint(canvas, at);
      if (shown < 1) {
        // 蓋一層紙色再拿掉就是淡入，不必每一幀重排字或另開圖層。
        canvas.drawRect(
          (at & label.size).inflate(1),
          Paint()..color = _ink.paper.withValues(alpha: 1 - shown),
        );
      }
    }
  }

  TextPainter _label(
    String text, {
    required String key,
    required Color color,
    required double maxWidth,
  }) => _labels.putIfAbsent(
    key,
    () => TextPainter(
      text: TextSpan(
        text: text,
        style: _textStyle.copyWith(color: color, fontWeight: FontWeight.w600),
      ),
      textDirection: _textDirection,
      textScaler: _textScaler,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth),
  );

  /// 縮到很小時，框住目前這一章的小框最少多大。
  static const Size _leastFrame = Size(13, 20);

  /// 正文那一整面在地圖上的範圍 [view]，在畫面上的樣子；縮小後就是目前
  /// 位置的小框。
  RRect sheetOf(Rect view, BookMapCamera camera, Size screen) {
    final rect =
        camera.toScreen(view.topLeft, screen) & (view.size * camera.zoom);
    final frame = Rect.fromCenter(
      center: rect.center,
      width: math.max(rect.width, _leastFrame.width),
      height: math.max(rect.height, _leastFrame.height),
    );
    // 正文一樣大時沒有圓角，縮開一點就圓起來。
    final round = ((1 - camera.zoom) / .3).clamp(0.0, 1.0) * 22;
    return RRect.fromRectAndRadius(
      frame,
      Radius.circular(math.min(round, frame.width * .3)),
    );
  }

  /// [sheet] 的框；越小線越粗越濃，外圍留一圈紙色。
  void paintSheet(Canvas canvas, RRect sheet, double opacity) {
    if (opacity <= 0) return;
    final small = ((90 - sheet.width) / 70).clamp(0.0, 1.0);
    final width = ui.lerpDouble(1, 2, small)!;
    Paint stroke(double width, Color color) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = color;
    if (small > 0) {
      canvas.drawRRect(
        sheet.inflate(width),
        stroke(width + 2, _ink.paper.withValues(alpha: opacity * small)),
      );
    }
    canvas.drawRRect(
      sheet,
      stroke(
        width,
        _ink.label.withValues(alpha: opacity * ui.lerpDouble(.38, 1, small)!),
      ),
    );
  }

  /// 墨從 [from] 往外暈開，離得遠的章晚一點亮。蓋一層中間空的紙色，不必
  /// 逐章算深淺；[open] 從 0 到 1。
  void paintVeil(
    Canvas canvas,
    Size screen,
    BookMapCamera camera,
    BookMapSpot from,
    double open,
  ) {
    final center = camera.toScreen(
      layout.pointOf(from.chapter, from.fraction),
      screen,
    );
    final whole = Offset.zero & screen;
    final reach = [
      whole.topLeft,
      whole.topRight,
      whole.bottomLeft,
      whole.bottomRight,
    ].fold(0.0, (far, corner) => math.max(far, (corner - center).distance));
    // 邊緣暈開多寬，與一開始就亮著多大，都照到最遠那個角的比例。
    const soft = .55;
    final outer = reach * ui.lerpDouble(soft, 1.02 + soft, open)! + 1;
    final inner = outer - reach * soft;
    if (inner >= reach) return;
    canvas.drawRect(
      whole,
      Paint()
        ..shader = ui.Gradient.radial(
          center,
          outer,
          [_ink.paper.withValues(alpha: 0), _ink.paper],
          [inner / outer, 1],
        ),
    );
  }

  /// 目前的位置（[current] 是正文那一整面在螢幕上的框，縮放時會另外畫），
  /// 與跳走前原本在讀的地方：那一章的左緣夾一條書籤帶，[homeLabel] 接在帶子
  /// 下端。
  void paintPlaces(
    Canvas canvas,
    Size screen,
    BookMapCamera camera, {
    required RRect current,
    required bool drawCurrent,
    required BookMapSpot? home,
    required String homeLabel,
    required double opacity,
  }) {
    if (opacity <= 0) return;
    final place = home == null ? null : _ribbonOf(home.chapter, camera, screen);
    if (place != null) {
      final band = place.band;
      final ribbon = RRect.fromRectAndRadius(
        band,
        Radius.circular(band.width / 2),
      );
      canvas
        ..drawRRect(
          ribbon.inflate(2),
          Paint()..color = _ink.paper.withValues(alpha: opacity),
        )
        ..drawRRect(
          ribbon,
          Paint()..color = _ink.home.withValues(alpha: opacity),
        );
    }
    if (drawCurrent) paintSheet(canvas, current, opacity);
    if (place != null) {
      _paintTag(canvas, screen, camera, current, place, homeLabel, opacity);
    }
  }

  void _paintTag(
    Canvas canvas,
    Size screen,
    BookMapCamera camera,
    RRect current,
    _Ribbon place,
    String homeLabel,
    double opacity,
  ) {
    final placed = _tagOf(homeLabel, camera, screen, current, place);
    final band = place.band;
    if (placed == null) return;
    final (:rect, :shown) = placed;
    // 小尖角指著那條書籤帶。
    final above = rect.center.dy < band.center.dy;
    final base = above ? rect.bottom - .5 : rect.top + .5;
    final x = band.center.dx.clamp(
      rect.left + _tagCorner + _tipReach,
      rect.right - _tagCorner - _tipReach,
    );
    final tip = Path()
      ..moveTo(x - _tipReach, base)
      ..lineTo(band.center.dx, above ? base + _tipReach : base - _tipReach)
      ..lineTo(x + _tipReach, base)
      ..close();
    final round = RRect.fromRectAndRadius(
      rect,
      const Radius.circular(_tagCorner),
    );
    final halo = Paint()
      ..color = _ink.paper
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 5;
    final fill = Paint()..color = _ink.tag;
    // 底與字一起淡：這一小塊另開一層，字不會突然跳出來。
    final fades = opacity * shown < 1;
    if (fades) {
      canvas.saveLayer(
        rect.inflate(12),
        Paint()..color = Color.fromRGBO(0, 0, 0, opacity * shown),
      );
    }
    canvas
      ..drawRRect(round, halo)
      ..drawPath(tip, halo)
      ..drawRRect(round, fill)
      ..drawPath(tip, fill);
    _homeText(homeLabel, screen).paint(canvas, rect.topLeft + _tagPadding);
    if (fades) canvas.restore();
  }

  static const double _tagCorner = 8;
  static const double _tipReach = 6;
  static const Offset _tagPadding = Offset(12, 5);

  /// 原處的標籤離書籤帶多遠。
  static const double _tagGap = 8;

  TextPainter _homeText(String text, Size screen) => _label(
    text,
    key: 'home $text',
    color: _ink.label,
    maxWidth: math.min(_textScaler.scale(_homeWidth), screen.width - 48),
  );

  /// 原處的書籤帶：從那一章的左緣垂到這一排的底，標籤接在下端就不壓到同一
  /// 排較長的章。縮得很小時蓋住整格。
  _Ribbon? _ribbonOf(int chapter, BookMapCamera camera, Size screen) {
    final ink = _inkRectOf(chapter);
    final left = camera.toScreen(ink.topLeft, screen);
    // 短章可能已經完全捲走，書籤帶的末端卻還在行間。畫圖和點擊都以章為準。
    final chapterRect = left & (ink.size * camera.zoom);
    if (!chapterRect.overlaps(
      Rect.fromLTRB(0, _labelBand.top, screen.width, _labelBand.bottom),
    )) {
      return null;
    }
    final inkWidth = ink.width * camera.zoom;
    final foot = left.dy + layout.cell * camera.zoom;
    const width = 6.0;
    final band = Rect.fromLTWH(
      ui.lerpDouble(
        left.dx + (inkWidth - width) / 2,
        left.dx - width - 2,
        ((inkWidth - 6) / 10).clamp(0.0, 1.0),
      )!,
      left.dy - 1,
      width,
      math.max(foot - left.dy, 14) + 2,
    );
    return (band: band, chapter: chapterRect);
  }

  /// 原處的標籤放在哪裡、看得多清楚；不該出現時是 null。
  ///
  /// 原處多半是讀到的最前面，下面那一排還沒讀：標籤放下面，不蓋掉讀過的
  /// 地方。下面放不下或會蓋到目前的位置時才放上面。那一章不在畫面裡時收掉，
  /// 不會指著別的章；畫面上寫得出章名時也收掉，不蓋住底下那一排的章名。
  ({Rect rect, double shown})? _tagOf(
    String text,
    BookMapCamera camera,
    Size screen,
    RRect current,
    _Ribbon place,
  ) {
    // 帶子在章的左邊，章本身滑出標籤能放的範圍時就只留帶子。
    final safe = Rect.fromLTRB(
      12,
      _labelBand.top,
      screen.width - 12,
      _labelBand.bottom,
    );
    if (!place.chapter.overlaps(safe)) return null;
    final band = place.band;
    final inside = band.intersect(safe);
    final titled = _titlesIn(
      screen,
      camera,
    ).fold(-1.0, (most, title) => math.max(most, title.shown));
    final shown = math.min(
      -titled,
      math.min(inside.width / band.width, inside.height / 14),
    );
    if (shown <= 0) return null;
    final label = _homeText(text, screen);
    final width = math.min(label.width + _tagPadding.dx * 2, screen.width - 24);
    final height = label.height + _tagPadding.dy * 2;
    // 靠近邊緣時只挪標籤，尖角還是指向帶子。
    final left = ui.clampDouble(
      band.center.dx - width / 2,
      12.0,
      math.max(12.0, screen.width - 12 - width),
    );
    Rect at(double top) => Rect.fromLTWH(left, top, width, height);
    final below = at(band.bottom + _tagGap);
    final above = at(band.top - _tagGap - height);
    bool fits(Rect rect) =>
        rect.top >= _labelBand.top &&
        rect.bottom <= _labelBand.bottom &&
        !rect.inflate(_tagGap).overlaps(current.outerRect);
    if (fits(below)) return (rect: below, shown: shown);
    if (fits(above)) return (rect: above, shown: shown);
    return null;
  }

  /// 小框與書籤帶縮得很小，點在旁邊多遠以內也算點中。
  static const Size _leastTouch = Size(40, 40);

  /// 點在目前位置的框 [current] 裡是 [BookMapPlace.here]；框外的書籤帶與標籤
  /// 是 [BookMapPlace.home]。兩者都沒點中時看旁邊離哪個近，但章名照樣是那一章。
  BookMapPlace? placeAt(
    Offset point,
    Size screen,
    BookMapCamera camera, {
    required RRect current,
    required BookMapSpot? home,
    required String homeLabel,
  }) {
    if (current.contains(point)) return BookMapPlace.here;
    final place = home == null ? null : _ribbonOf(home.chapter, camera, screen);
    final tag = place == null
        ? null
        : _tagOf(homeLabel, camera, screen, current, place)?.rect;
    final toHome = math.min(
      place != null && place.band.inflate(12).contains(point)
          ? _gapTo(place.band, point)
          : double.infinity,
      tag != null && tag.inflate(8).contains(point)
          ? _gapTo(tag, point)
          : double.infinity,
    );
    if (toHome == 0) return BookMapPlace.home;
    if (_titleAt(point, screen, camera) != null) return null;
    final frame = current.outerRect;
    final near = Rect.fromCenter(
      center: frame.center,
      width: math.max(frame.width, _leastTouch.width),
      height: math.max(frame.height, _leastTouch.height),
    );
    if (near.contains(point) && _gapTo(frame, point) <= toHome) {
      return BookMapPlace.here;
    }
    return toHome.isFinite ? BookMapPlace.home : null;
  }

  static double _gapTo(Rect rect, Offset point) => Offset(
    math.max(0, math.max(rect.left - point.dx, point.dx - rect.right)),
    math.max(0, math.max(rect.top - point.dy, point.dy - rect.bottom)),
  ).distance;

  int? _titleAt(Offset point, Size screen, BookMapCamera camera) {
    for (final title in _titlesIn(screen, camera)) {
      if (title.shown > 0 && (title.at & title.label.size).contains(point)) {
        return title.chapter;
      }
    }
    return null;
  }

  /// 點在 [point] 是哪一章的什麼地方；點章名是那一章的開頭。
  BookMapSpot spotAt(Offset point, Size screen, BookMapCamera camera) =>
      switch (_titleAt(point, screen, camera)) {
        final chapter? => (chapter: chapter, fraction: 0),
        null => layout.nearest(camera.toWorld(point, screen)),
      };

  void _clearLabels() {
    for (final label in _labels.values) {
      label.dispose();
    }
    _labels.clear();
  }

  void dispose() {
    outlines.dispose();
    for (final tile in _tiles) {
      tile?.dispose();
    }
    for (final vertices in _lines.values) {
      vertices.dispose();
    }
    _lines.clear();
    _clearLabels();
  }
}

/// 一批實色的圓角長條，一次交給繪圖端。打開地圖那一幀就要做幾百條，所以每個
/// 角的切法先算好，頂點直接寫進陣列。
final class _Shapes {
  /// 圓角一角切 [corner] 段。
  _Shapes(int corner)
    : _corner = [
        for (var i = 0; i <= corner; i++)
          (
            drop: 1 - math.sin(math.pi / 2 * (corner - i) / corner),
            inset: 1 - math.sin(math.pi / 2 * i / corner),
          ),
      ];

  /// 圓角由尖端往直邊，每一點離頂端與側邊多遠，照半徑的比例。
  final List<({double drop, double inset})> _corner;

  Float32List _positions = Float32List(_pointsPerStrip * 2 * 16);
  Int32List _colors = Int32List(_pointsPerStrip * 16);

  /// 已經有幾截；一截是兩個三角形。
  int _count = 0;
  static const int _pointsPerStrip = 6;

  /// 圓角長條 [rect] 在 [top] 到 [bottom] 之間的那一截，左邊從 [from] 切起。
  void addBar(
    Rect rect,
    double radius,
    Color color, {
    double? top,
    double? bottom,
    double? from,
  }) {
    final low = top ?? rect.top;
    final high = bottom ?? rect.bottom;
    final side = from ?? rect.left;
    final r = math.max(
      0.0,
      math.min(radius, math.min(rect.width, rect.height) / 2),
    );
    final last = _strips;
    reserve(1);
    final positions = _positions;
    final first = _count;
    var p = first * _pointsPerStrip * 2;
    var y0 = rect.top;
    var in0 = r;
    // 上圓角、中段、下圓角，一截一截由上往下。
    for (var i = 1; i <= last; i++) {
      final upper = i < _corner.length;
      final at = _corner[upper ? i : last - i];
      final y1 = upper ? rect.top + r * at.drop : rect.bottom - r * at.drop;
      final in1 = r * at.inset;
      final a = y0 > low ? y0 : low;
      final b = y1 < high ? y1 : high;
      if (b > a) {
        final slope = (in1 - in0) / (y1 - y0);
        final insetA = in0 + slope * (a - y0);
        final insetB = in0 + slope * (b - y0);
        final leftA = math.max(rect.left + insetA, side);
        final leftB = math.max(rect.left + insetB, side);
        final rightA = rect.right - insetA;
        final rightB = rect.right - insetB;
        positions[p] = leftA;
        positions[p + 1] = a;
        positions[p + 2] = rightA;
        positions[p + 3] = a;
        positions[p + 4] = rightB;
        positions[p + 5] = b;
        positions[p + 6] = leftA;
        positions[p + 7] = a;
        positions[p + 8] = rightB;
        positions[p + 9] = b;
        positions[p + 10] = leftB;
        positions[p + 11] = b;
        p += _pointsPerStrip * 2;
        _count++;
      }
      y0 = y1;
      in0 = in1;
    }
    _colors.fillRange(
      first * _pointsPerStrip,
      _count * _pointsPerStrip,
      color.toARGB32(),
    );
  }

  /// 一條最多切成幾截。
  int get _strips => _corner.length * 2 - 1;

  /// 再放得下 [bars] 條；知道有很多條時先說，不必一次次放大重抄。
  void reserve(int bars) {
    final points = (_count + bars * _strips) * _pointsPerStrip;
    if (points <= _colors.length) return;
    final length = math.max(points, _colors.length * 2);
    _positions = Float32List(length * 2)..setAll(0, _positions);
    _colors = Int32List(length)..setAll(0, _colors);
  }

  ui.Vertices? build() => _count == 0
      ? null
      : ui.Vertices.raw(
          ui.VertexMode.triangles,
          Float32List.sublistView(_positions, 0, _count * _pointsPerStrip * 2),
          colors: Int32List.sublistView(_colors, 0, _count * _pointsPerStrip),
        );
}
