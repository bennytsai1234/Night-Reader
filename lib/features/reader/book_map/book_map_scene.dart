import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:night_reader/features/reader/book_map/book_map_camera.dart';
import 'package:night_reader/features/reader/book_map/book_map_ink.dart';
import 'package:night_reader/features/reader/book_map/book_map_layout.dart';
import 'package:night_reader/features/reader/book_map/book_map_outline.dart';
import 'package:night_reader/features/reader/book_map/book_map_trace.dart';

/// 地圖上的一個地方：第幾章、章內比例。
typedef BookMapSpot = ({int chapter, double fraction});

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
    required this._textDirection,
    required this._look,
    required this._ink,
    required this._inset,
    required this._lineExtent,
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

  /// 章名最寬多少，超過就截斷。
  static const double _titleWidth = 132;

  /// 做一份形狀最多算幾章。
  static const int _chaptersPerSlice = 40;

  final BookMapLayout layout;
  final BookMapOutlines outlines;
  final BookMapTrace _trace;
  final String Function(int chapter) _titleOf;
  final TextDirection _textDirection;
  final BookMapLook _look;
  final double _lineExtent;

  /// 正文左右邊距：章的底色只塗到字寬。
  final double _inset;
  BookMapInk _ink;

  /// 手機裡有正文的章；還不知道時是 null，那時不畫整本。
  List<bool>? _stored;

  final List<ui.Vertices?> _tiles = List.filled(_tileCount, null);
  int _buildingTile = 0;
  int _nextChapter = 0;
  _Shapes _shapes = _Shapes();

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
    _restartTiles();
    for (final vertices in _lines.values) {
      vertices.dispose();
    }
    _lines.clear();
    _clearLabels();
  }

  void _restartTiles() {
    for (var i = 0; i < _tileCount; i++) {
      _tiles[i]?.dispose();
      _tiles[i] = null;
    }
    _buildingTile = 0;
    _nextChapter = 0;
    _shapes = _Shapes();
  }

  /// 做一小份形狀；沒有事做時傳回 false。先做附近的段落輪廓。
  bool prepare() {
    final outlined = outlines.prepare();
    if (outlined != null) {
      // 線條也在這裡做好，畫到它的那一幀只要交出去。
      _linesOf(outlined, outlines[outlined]!);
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
      _addBlock(_shapes, _nextChapter);
    }
    if (_nextChapter >= end) {
      _tiles[_buildingTile++] = _shapes.build();
      _shapes = _Shapes();
    }
    return true;
  }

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

  /// 一章的底色，照讀過的樣子分段。還沒下載的只畫左邊一條細的：長度是估的，
  /// 裡面還沒有字。
  void _addBlock(_Shapes shapes, int chapter) {
    final rect = _inkRectOf(chapter);
    final stored = _isStored(chapter);
    for (final part in _trace.partsOf(chapter)) {
      final top = rect.top + rect.height * part.from;
      final bottom = rect.top + rect.height * part.to;
      final right = stored || part.marks != 0
          ? rect.right
          : rect.left + rect.width * .22;
      shapes.add(rect.left, top, right, bottom, _ink.fillOf(part.marks));
      if (BookMapInk.showsHeardBeside(part.marks)) {
        shapes.add(
          rect.right - rect.width * .34,
          top,
          rect.right,
          bottom,
          _ink.heard,
        );
      }
    }
  }

  ui.Vertices _linesOf(int chapter, BookMapOutline outline) =>
      _lines.putIfAbsent(chapter, () {
        final rect = _inkRectOf(chapter);
        final shapes = _Shapes();
        final parts = _trace.partsOf(chapter);
        final thickness = outline.lineShare * rect.height * .46;
        var part = 0;
        for (var i = 0; i < outline.lineCount; i++) {
          final share = outline.topOf(i);
          while (part + 1 < parts.length && parts[part].to <= share) {
            part++;
          }
          final top =
              rect.top + (share + outline.lineShare * .27) * rect.height;
          final marks = parts[part].marks;
          final left = rect.left + rect.width * outline.leftOf(i);
          final right = rect.left + rect.width * outline.rightOf(i);
          shapes.add(left, top, right, top + thickness, _ink.fillOf(marks));
          if (BookMapInk.showsHeardBeside(marks)) {
            final split = rect.left + rect.width * .66;
            if (right > split) {
              shapes.add(
                math.max(left, split),
                top,
                right,
                top + thickness,
                _ink.heard,
              );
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

  void paint(Canvas canvas, Size screen, BookMapCamera camera) {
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
      _paintChapters(canvas, visible, camera);
    }
    canvas.restore();
    if (visible != null) _paintTitles(canvas, screen, camera, visible);
  }

  void _paintChapters(Canvas canvas, List<int> visible, BookMapCamera camera) {
    // 一行在畫面上不到 1.2 時看不出是字，照底色畫；到 3 時全換成段落輪廓。
    final close = ((_lineExtent * camera.zoom - 1.2) / 1.8).clamp(0.0, 1.0);
    final blocks = _Shapes();
    final faded = _Shapes();
    final outlined = <int>[];
    for (final chapter in visible) {
      final ready = close > 0 && outlines[chapter] != null;
      if (ready) outlined.add(chapter);
      if (!ready) {
        _addBlock(blocks, chapter);
      } else if (close < 1) {
        _addBlock(faded, chapter);
      }
    }
    void draw(ui.Vertices? vertices, double opacity) {
      if (vertices == null) return;
      canvas.drawVertices(
        vertices,
        BlendMode.dst,
        Paint()..color = Color.fromRGBO(255, 255, 255, opacity),
      );
    }

    final block = blocks.build();
    final fading = faded.build();
    // 段落輪廓的線條約占一半面積：還沒有輪廓的章跟著淡一半，旁邊才不會
    // 看起來比較亮。
    draw(block, 1 - close * .5);
    draw(fading, 1 - close);
    block?.dispose();
    fading?.dispose();
    for (final chapter in outlined) {
      draw(_linesOf(chapter, outlines[chapter]!), close);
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
    final visible = layout.chaptersIn(
      camera.viewOf(screen),
      limit: _maxChapters,
    );
    _untitled = [
      if (visible != null)
        for (final chapter in _titled(screen, camera, visible))
          if (!_labels.containsKey(_titleKey(chapter))) chapter,
    ];
  }

  /// 章在畫面上夠寬時，上緣看得到的那幾章寫章名。
  Iterable<int> _titled(Size screen, BookMapCamera camera, List<int> visible) {
    if (_titleOpacity(camera) <= 0 || visible.length > 60) return const [];
    return visible
        .where((chapter) {
          final top = camera.toScreen(layout.rectOf(chapter).topLeft, screen);
          return top.dy >= -40 && top.dy <= screen.height;
        })
        .take(_maxTitles);
  }

  double _titleOpacity(BookMapCamera camera) =>
      ((layout.rectOf(0).width * camera.zoom - _titleWidth - 16) / 40).clamp(
        0.0,
        1.0,
      );

  String _titleKey(int chapter) => 'title $chapter ${_isStored(chapter)}';

  TextPainter _titleLabel(int chapter) => _label(
    _isStored(chapter) ? _titleOf(chapter) : '${_titleOf(chapter)}　未下載',
    key: _titleKey(chapter),
    color: _ink.label,
    maxWidth: _titleWidth,
  );

  void _paintTitles(
    Canvas canvas,
    Size screen,
    BookMapCamera camera,
    List<int> visible,
  ) {
    final opacity = _titleOpacity(camera);
    for (final chapter in _titled(screen, camera, visible)) {
      // 排字留給 [prepare]，這一幀還沒好的下一幀再寫。
      final label = _labels[_titleKey(chapter)];
      if (label == null) continue;
      final top = camera.toScreen(_inkRectOf(chapter).topLeft, screen);
      final box = (top & label.size).inflate(3);
      if (opacity < .5) {
        // 淡入前半段只讓出底色，字還沒出現；不必每一幀重排字或另開圖層。
        canvas.drawRect(
          box,
          Paint()..color = _ink.paper.withValues(alpha: opacity * 2),
        );
      } else {
        canvas.drawRect(box, Paint()..color = _ink.paper);
        label.paint(canvas, top);
        if (opacity < 1) {
          canvas.drawRect(
            box,
            Paint()..color = _ink.paper.withValues(alpha: 2 - opacity * 2),
          );
        }
      }
    }
  }

  TextPainter _label(
    String text, {
    required String key,
    required Color color,
    double maxWidth = double.infinity,
  }) => _labels.putIfAbsent(
    key,
    () => TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: 13,
          height: 1.3,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: _textDirection,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth),
  );

  /// 現在的位置，與跳走前原本在讀的地方（[home]，沒跳走時是 null）。
  void paintPlaces(
    Canvas canvas,
    Size screen,
    BookMapCamera camera, {
    required BookMapSpot here,
    required BookMapSpot? home,
    required double opacity,
  }) {
    if (opacity <= 0) return;
    Color fade(Color color) => color.withValues(alpha: color.a * opacity);
    Offset at(BookMapSpot spot) =>
        camera.toScreen(layout.pointOf(spot.chapter, spot.fraction), screen);
    final now = at(here);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = fade(_ink.label);
    final halo = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..color = fade(_ink.paper);
    canvas
      ..drawCircle(now, 7, halo)
      ..drawCircle(now, 7, stroke);
    if (home == null) return;
    final spot = at(home);
    final solid = Paint()..color = fade(_ink.home);
    switch (_look) {
      case BookMapLook.scroll:
        canvas
          ..drawCircle(
            spot,
            14,
            Paint()..color = fade(_ink.home.withValues(alpha: .28)),
          )
          ..drawCircle(spot, 8, Paint()..color = fade(_ink.paper))
          ..drawCircle(spot, 6, solid);
      case BookMapLook.tiles:
        final rect = layout.rectOf(home.chapter);
        final cell = Rect.fromCenter(
          center: camera.toScreen(rect.center, screen),
          width: math.max(16, rect.width * camera.zoom + 6),
          height: math.max(22, rect.height * camera.zoom + 6),
        );
        canvas
          ..drawRect(
            cell,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 6
              ..color = fade(_ink.paper),
          )
          ..drawRect(
            cell,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 3
              ..color = fade(_ink.home),
          );
      case BookMapLook.volumes:
        final line = Paint()
          ..strokeWidth = 2
          ..color = fade(_ink.home);
        final flag = _flagRect(spot, screen, _homeLabel(home.chapter));
        canvas.drawLine(
          spot,
          Offset(spot.dx, flag.top < spot.dy ? flag.bottom : flag.top),
          line,
        );
        canvas
          ..drawCircle(spot, 5, Paint()..color = fade(_ink.paper))
          ..drawCircle(spot, 3.5, solid);
    }
    final text = _homeLabel(home.chapter);
    final flag = _flagRect(spot, screen, text);
    canvas.drawRRect(
      RRect.fromRectAndRadius(flag, const Radius.circular(14)),
      solid,
    );
    if (opacity > .5) {
      text.paint(canvas, flag.topLeft + const Offset(12, 5.5));
    }
  }

  TextPainter _homeLabel(int chapter) =>
      _label('原本在第 ${chapter + 1} 章', key: 'home $chapter', color: _ink.onHome);

  static Rect _flagRect(Offset spot, Size screen, TextPainter text) {
    final width = text.width + 24;
    const height = 28.0;
    final left = (spot.dx - width / 2)
        .clamp(12.0, math.max(12.0, screen.width - width - 12))
        .toDouble();
    final top = spot.dy < 120 ? spot.dy + 26 : spot.dy - 26 - height;
    return Rect.fromLTWH(left, top, width, height);
  }

  /// 點在原處的標示或它的字上。
  bool hitsHome(
    Offset point,
    Size screen,
    BookMapCamera camera,
    BookMapSpot home,
  ) {
    final spot = camera.toScreen(
      layout.pointOf(home.chapter, home.fraction),
      screen,
    );
    return (point - spot).distance < 24 ||
        _flagRect(
          spot,
          screen,
          _homeLabel(home.chapter),
        ).inflate(8).contains(point);
  }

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

/// 一批實色的長方形，一次交給繪圖端。
final class _Shapes {
  Float32List _positions = Float32List(12 * 16);
  Int32List _colors = Int32List(6 * 16);
  int _count = 0;

  void add(double left, double top, double right, double bottom, Color color) {
    if (_count * 6 == _colors.length) {
      _positions = Float32List(_positions.length * 2)..setAll(0, _positions);
      _colors = Int32List(_colors.length * 2)..setAll(0, _colors);
    }
    final p = _count * 12;
    _positions
      ..[p] = left
      ..[p + 1] = top
      ..[p + 2] = right
      ..[p + 3] = top
      ..[p + 4] = right
      ..[p + 5] = bottom
      ..[p + 6] = left
      ..[p + 7] = top
      ..[p + 8] = right
      ..[p + 9] = bottom
      ..[p + 10] = left
      ..[p + 11] = bottom;
    _colors.fillRange(_count * 6, _count * 6 + 6, color.toARGB32());
    _count++;
  }

  ui.Vertices? build() => _count == 0
      ? null
      : ui.Vertices.raw(
          ui.VertexMode.triangles,
          Float32List.sublistView(_positions, 0, _count * 12),
          colors: Int32List.sublistView(_colors, 0, _count * 6),
        );
}
