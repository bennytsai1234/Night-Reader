import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'package:night_reader/features/reader/features/settings/reader_page_turn_effect.dart';

/// 一次視口快照翻頁的結果。
enum ReaderPageFlipResult {
  /// 動畫播完並已把正文移到目標位置。
  completed,

  /// 被使用者拖動、頁面關閉或換章等打斷，位置留給接手的一方。
  cancelled,

  /// 這台裝置或這個時機拍不到快照，呼叫端改走舊的捲動翻頁。
  unavailable,
}

/// 一次翻頁畫面的兩張截圖與方向；[to] 為 null 時只畫 [from]。
final class ReaderPageFlipScene {
  const ReaderPageFlipScene({
    required this.from,
    required this.to,
    required this.effect,
    required this.forward,
  });

  final ui.Image from;
  final ui.Image? to;
  final ReaderPageTurnEffect effect;
  final bool forward;
}

/// 覆蓋在正文上的雙頁快照翻頁畫面。
///
/// [from] 是翻頁前的頁面，[to] 是翻頁後的頁面；[to] 為 null 時只畫 [from]
/// （拍新頁那幾幀用它蓋住底下的正文）。[progress] 從 0 播到 1。
final class ReaderPageFlipOverlay extends StatefulWidget {
  const ReaderPageFlipOverlay({
    super.key,
    required this.from,
    required this.to,
    required this.progress,
    required this.effect,
    required this.forward,
    required this.backgroundColor,
  });

  final ui.Image from;
  final ui.Image? to;
  final Animation<double> progress;
  final ReaderPageTurnEffect effect;
  final bool forward;
  final Color backgroundColor;

  @override
  State<ReaderPageFlipOverlay> createState() => _ReaderPageFlipOverlayState();
}

class _ReaderPageFlipOverlayState extends State<ReaderPageFlipOverlay> {
  static final Float64List _identity = Float64List.fromList(<double>[
    1, 0, 0, 0, //
    0, 1, 0, 0, //
    0, 0, 1, 0, //
    0, 0, 0, 1, //
  ]);

  ui.Image? _shaderImage;
  ui.ImageShader? _shader;

  ui.ImageShader _shaderFor(ui.Image image) {
    if (identical(_shaderImage, image) && _shader != null) return _shader!;
    _shader?.dispose();
    _shaderImage = image;
    return _shader = ui.ImageShader(
      image,
      ui.TileMode.clamp,
      ui.TileMode.clamp,
      _identity,
      filterQuality: ui.FilterQuality.low,
    );
  }

  @override
  void dispose() {
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: CustomPaint(
        painter: ReaderPageFlipPainter(
          from: widget.from,
          to: widget.to,
          progress: widget.progress,
          effect: widget.effect,
          forward: widget.forward,
          backgroundColor: widget.backgroundColor,
          fromShader: _shaderFor(widget.from),
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

/// 把兩張視口快照畫成一頁翻動的樣子。
///
/// 覆蓋：新頁整張從右往左蓋上舊頁，舊頁不動，頁緣帶一條陰影；往回時反過來
/// 由舊頁往右滑開露出新頁。
///
/// 仿真：新頁鋪在底下，舊頁像紙一樣捲走。折線從右邊往左掃（往回由左往右），
/// 折線略彎，靠近折線的一段紙被壓縮、變暗，折線旁有一條捲起的紙邊和投在
/// 新頁上的陰影。舊頁的變形用一格細網格（drawVertices）取樣原本的截圖。
final class ReaderPageFlipPainter extends CustomPainter {
  ReaderPageFlipPainter({
    required this.from,
    required this.to,
    required this.progress,
    required this.effect,
    required this.forward,
    required this.backgroundColor,
    this.fromShader,
  }) : super(repaint: progress);

  final ui.Image from;
  final ui.Image? to;
  final Animation<double> progress;
  final ReaderPageTurnEffect effect;
  final bool forward;
  final Color backgroundColor;

  /// 由畫面持有的舊頁取樣 shader；沒給時這裡自己建一個。
  final ui.ImageShader? fromShader;

  static const int _rows = 8;
  static const int _cols = 32;
  static const int _vertexCount = (_rows + 1) * (_cols + 1);

  static final Float64List _identity = Float64List.fromList(<double>[
    1, 0, 0, 0, //
    0, 1, 0, 0, //
    0, 0, 1, 0, //
    0, 0, 0, 1, //
  ]);

  static final Int32List _whiteColors = Int32List.fromList(
    List<int>.filled(_vertexCount, 0xFFFFFFFF),
  );

  static final Uint16List _indices = _buildIndices();

  static Uint16List _buildIndices() {
    final indices = <int>[];
    for (var row = 0; row < _rows; row++) {
      for (var col = 0; col < _cols; col++) {
        final a = row * (_cols + 1) + col;
        final b = a + 1;
        final c = a + (_cols + 1);
        final d = c + 1;
        indices
          ..add(a)
          ..add(b)
          ..add(c)
          ..add(b)
          ..add(d)
          ..add(c);
      }
    }
    return Uint16List.fromList(indices);
  }

  final Paint _imagePaint = Paint()..filterQuality = ui.FilterQuality.low;
  final Paint _shapePaint = Paint()..isAntiAlias = true;
  final Paint _vertexPaint = Paint();
  final Float32List _positions = Float32List(_vertexCount * 2);
  final Float32List _texCoords = Float32List(_vertexCount * 2);
  ui.ImageShader? _fromShader;

  ui.ImageShader get _shader {
    return _fromShader ??=
        fromShader ??
        ui.ImageShader(
          from,
          ui.TileMode.clamp,
          ui.TileMode.clamp,
          _identity,
          filterQuality: ui.FilterQuality.low,
        );
  }

  Rect _full(ui.Image image) =>
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final target = to;
    final raw = progress.value.clamp(0.0, 1.0);
    if (target == null || raw <= 0) {
      _drawFull(canvas, from, size);
      canvas.restore();
      return;
    }
    if (raw >= 1) {
      _drawFull(canvas, target, size);
      canvas.restore();
      return;
    }
    final t = switch (effect) {
      ReaderPageTurnEffect.cover => Curves.easeOutCubic.transform(raw),
      ReaderPageTurnEffect.simulated => Curves.easeInOutCubic.transform(raw),
    };
    switch (effect) {
      case ReaderPageTurnEffect.cover:
        _paintCover(canvas, size, from, target, t);
      case ReaderPageTurnEffect.simulated:
        _paintSimulated(canvas, size, from, target, t);
    }
    canvas.restore();
  }

  void _drawFull(Canvas canvas, ui.Image image, Size size) {
    canvas.drawImageRect(image, _full(image), Offset.zero & size, _imagePaint);
  }

  void _paintCover(
    Canvas canvas,
    Size size,
    ui.Image from,
    ui.Image to,
    double t,
  ) {
    final w = size.width;
    final h = size.height;
    final shadowWidth = math.min(28.0, w * 0.08);
    if (forward) {
      _drawFull(canvas, from, size);
      final edge = w * (1 - t);
      final fade = (t / 0.12).clamp(0.0, 1.0);
      if (edge > 0 && fade > 0) {
        _shapePaint.shader = ui.Gradient.linear(
          Offset(edge - shadowWidth, 0),
          Offset(edge, 0),
          <Color>[
            const Color(0x00000000),
            Color.fromARGB((82 * fade).round(), 0, 0, 0),
          ],
        );
        canvas.drawRect(
          Rect.fromLTRB(edge - shadowWidth, 0, edge, h),
          _shapePaint,
        );
      }
      canvas.drawImageRect(
        to,
        _full(to),
        Rect.fromLTWH(edge, 0, w, h),
        _imagePaint,
      );
      _drawEdgeLine(canvas, edge, w, h, 0.18 * fade);
    } else {
      _drawFull(canvas, to, size);
      final offset = w * t;
      final fade = (1 - t).clamp(0.0, 1.0);
      if (offset > 0 && fade > 0) {
        _shapePaint.shader = ui.Gradient.linear(
          Offset(offset - shadowWidth, 0),
          Offset(offset, 0),
          <Color>[
            const Color(0x00000000),
            Color.fromARGB((82 * fade).round(), 0, 0, 0),
          ],
        );
        canvas.drawRect(
          Rect.fromLTRB(offset - shadowWidth, 0, offset, h),
          _shapePaint,
        );
      }
      canvas.drawImageRect(
        from,
        _full(from),
        Rect.fromLTWH(offset, 0, w, h),
        _imagePaint,
      );
      _drawEdgeLine(canvas, offset, w, h, 0.18 * fade);
    }
  }

  void _drawEdgeLine(
    Canvas canvas,
    double x,
    double w,
    double h,
    double alpha,
  ) {
    if (x <= 0 || x >= w || alpha <= 0) return;
    _shapePaint
      ..shader = null
      ..color = Color.fromARGB((alpha * 255).round(), 0, 0, 0);
    canvas.drawRect(Rect.fromLTWH(x - 0.5, 0, 1, h), _shapePaint);
  }

  void _paintSimulated(
    Canvas canvas,
    Size size,
    ui.Image from,
    ui.Image to,
    double t,
  ) {
    final w = size.width;
    final h = size.height;
    _drawFull(canvas, to, size);
    final envelope = math.sin(math.pi * t);
    final edge = forward ? w * (1 - t) : w * t;
    final bow = math.min(w * 0.07, 28.0) * envelope;
    final curl = math.min(w * 0.2, 72.0) * envelope;
    final shadowWidth = math.min(w * 0.1, 30.0);
    final rollWidth = math.max(1.5, 9.0 * envelope);
    double fold(double v) => forward
        ? edge + bow * math.sin(math.pi * v)
        : edge - bow * math.sin(math.pi * v);

    // 舊頁投在新頁上的陰影，沿著彎曲的折線。
    if (envelope > 0.01) {
      final path = _bandPath(
        size,
        (v) {
          final f = fold(v);
          return forward ? f : f - shadowWidth;
        },
        (v) {
          final f = fold(v);
          return forward ? f + shadowWidth : f;
        },
        16,
      );
      _shapePaint.shader = ui.Gradient.linear(
        Offset(forward ? edge : edge - shadowWidth, 0),
        Offset(forward ? edge + shadowWidth : edge, 0),
        forward
            ? <Color>[
                Color.fromARGB((88 * envelope).round(), 0, 0, 0),
                const Color(0x00000000),
              ]
            : <Color>[
                const Color(0x00000000),
                Color.fromARGB((88 * envelope).round(), 0, 0, 0),
              ],
      );
      canvas.drawPath(path, _shapePaint);
    }

    // 舊頁網格：大部分平面不動，靠折線的一段壓縮、往折線收起。
    if (edge > 0.25 || curl > 0.25) {
      _buildOldVertices(size, from, edge, bow, curl);
      _vertexPaint.shader = _shader;
      canvas.drawVertices(_vertices!, BlendMode.modulate, _vertexPaint);
    }

    // 靠折線的紙面變暗，做出紙捲起來的弧度。
    if (envelope > 0.01 && curl > 0.25) {
      final curlPath = _bandPath(
        size,
        (v) {
          final f = fold(v);
          return forward ? f - curl : f;
        },
        (v) {
          final f = fold(v);
          return forward ? f : f + curl;
        },
        16,
      );
      final paper = backgroundColor;
      final highlight = Color.lerp(paper, Colors.white, 0.28)!;
      _shapePaint.shader = ui.Gradient.linear(
        Offset(forward ? edge - curl : edge, 0),
        Offset(forward ? edge : edge + curl, 0),
        forward
            ? <Color>[
                const Color(0x00000000),
                Color.fromARGB((78 * envelope).round(), 0, 0, 0),
                highlight.withValues(alpha: 0.16 * envelope),
              ]
            : <Color>[
                highlight.withValues(alpha: 0.16 * envelope),
                Color.fromARGB((78 * envelope).round(), 0, 0, 0),
                const Color(0x00000000),
              ],
        forward ? <double>[0, 0.72, 1] : <double>[0, 0.28, 1],
      );
      canvas.drawPath(curlPath, _shapePaint);
    }

    // 折線旁的捲起紙邊：亮面到暗面，讓折線看起來有一點厚度。
    if (envelope > 0.01) {
      final paper = backgroundColor;
      final light = Color.lerp(paper, Colors.white, 0.55)!;
      final shade = Color.lerp(paper, Colors.black, 0.32)!;
      final lipPath = _bandPath(
        size,
        (v) {
          final f = fold(v);
          return forward ? f : f - rollWidth;
        },
        (v) {
          final f = fold(v);
          return forward ? f + rollWidth : f;
        },
        16,
      );
      _shapePaint.shader = ui.Gradient.linear(
        Offset(forward ? edge : edge - rollWidth, 0),
        Offset(forward ? edge + rollWidth : edge, 0),
        forward ? <Color>[light, shade] : <Color>[shade, light],
      );
      canvas.drawPath(lipPath, _shapePaint);

      // 折線本身一條細暗邊。
      final crease = Path();
      for (var j = 0; j <= 16; j++) {
        final v = j / 16;
        final point = Offset(fold(v), v * h);
        if (j == 0) {
          crease.moveTo(point.dx, point.dy);
        } else {
          crease.lineTo(point.dx, point.dy);
        }
      }
      _shapePaint
        ..shader = null
        ..color = Color.fromARGB((64 * envelope).round(), 0, 0, 0)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4;
      canvas.drawPath(crease, _shapePaint);
      _shapePaint.style = PaintingStyle.fill;
    }
  }

  ui.Vertices? _vertices;

  void _buildOldVertices(
    Size size,
    ui.Image image,
    double edge,
    double bow,
    double curl,
  ) {
    final w = size.width;
    final h = size.height;
    final imageWidth = image.width.toDouble();
    final imageHeight = image.height.toDouble();
    var k = 0;
    for (var row = 0; row <= _rows; row++) {
      final v = row / _rows;
      final y = v * h;
      final fold = forward
          ? edge + bow * math.sin(math.pi * v)
          : edge - bow * math.sin(math.pi * v);
      for (var col = 0; col <= _cols; col++) {
        final x = col / _cols * w;
        double sx;
        double texX;
        if (curl <= 0.001) {
          sx = x;
          texX = x;
        } else if (forward) {
          final flatEnd = fold - curl;
          if (x <= flatEnd) {
            sx = x;
            texX = x;
          } else if (x <= fold) {
            final u = (x - flatEnd) / curl;
            sx = flatEnd + curl * math.sin(u * math.pi / 2);
            texX = x;
          } else {
            sx = fold;
            texX = fold;
          }
        } else {
          final flatStart = fold + curl;
          if (x >= flatStart) {
            sx = x;
            texX = x;
          } else if (x >= fold) {
            final u = (x - fold) / curl;
            sx = fold + curl * (1 - math.cos(u * math.pi / 2));
            texX = x;
          } else {
            sx = fold;
            texX = fold;
          }
        }
        _positions[k] = sx;
        _positions[k + 1] = y;
        _texCoords[k] = texX / w * imageWidth;
        _texCoords[k + 1] = y / h * imageHeight;
        k += 2;
      }
    }
    _vertices = ui.Vertices.raw(
      ui.VertexMode.triangles,
      _positions,
      colors: _whiteColors,
      textureCoordinates: _texCoords,
      indices: _indices,
    );
  }

  Path _bandPath(
    Size size,
    double Function(double v) left,
    double Function(double v) right,
    int steps,
  ) {
    final path = Path();
    for (var j = 0; j <= steps; j++) {
      final v = j / steps;
      final x = left(v);
      final y = v * size.height;
      if (j == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    for (var j = steps; j >= 0; j--) {
      final v = j / steps;
      path.lineTo(right(v), v * size.height);
    }
    path.close();
    return path;
  }

  @override
  bool shouldRepaint(covariant ReaderPageFlipPainter oldDelegate) {
    return !identical(oldDelegate.from, from) ||
        !identical(oldDelegate.to, to) ||
        oldDelegate.progress != progress ||
        oldDelegate.effect != effect ||
        oldDelegate.forward != forward ||
        oldDelegate.backgroundColor != backgroundColor;
  }
}
