import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

/// 同一片正文即將送上螢幕時，把首次出現或已失效的字一起畫。
/// 區塊仍各自持有繪製層，原本就在畫面上的文字不參與這次製圖。
final class TextPaintBatch {
  final _pending = <_TextLayer>{};

  void paint(
    PaintingContext context,
    Offset offset,
    Size size,
    Offset origin,
    double ratio,
    ui.Paragraph paragraph,
    double localTop,
  ) {
    // 整頁移動整數個實體像素。小數部分留在字形的原始落點，
    // 將各塊按實體像素整齊排入同一張影像，再一比一取回。
    final phase = Offset(origin.dx % 1, origin.dy % 1);
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..translate(phase.dx, phase.dy)
      ..scale(ratio)
      ..clipRect(Offset.zero & size)
      ..drawParagraph(paragraph, Offset(0, -localTop));
    final layer = _TextLayer(
      this,
      recorder.endRecording(),
      (size.width * ratio + phase.dx).ceil(),
      (size.height * ratio + phase.dy).ceil(),
      offset - phase / ratio,
      ratio,
    );
    _pending.add(layer);
    context.addLayer(layer);
  }

  // 所有可見區塊都畫完後，第一個需要合成的圖層才送出這批文字。
  void _flush() {
    if (_pending.isEmpty) return;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    var width = 0;
    var height = 0;
    for (final layer in _pending) {
      canvas.drawPicture(layer._picture);
      canvas.translate(0, layer.height.toDouble());
      width = math.max(width, layer.width);
      height += layer.height;
    }
    final picture = recorder.endRecording();
    try {
      final image = picture.toImageSync(width, height);
      try {
        var top = 0;
        for (final layer in _pending) {
          layer._useImage(image, top.toDouble());
          top += layer.height;
        }
        _pending.clear();
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  }
}

final class _TextLayer extends Layer {
  _TextLayer(
    this._batch,
    this._picture,
    this.width,
    this.height,
    this.offset,
    this.ratio,
  );

  final TextPaintBatch _batch;
  ui.Picture _picture;
  final int width;
  final int height;
  final Offset offset;
  final double ratio;

  static final _pixels = Paint()
    ..filterQuality = FilterQuality.none
    ..isAntiAlias = false;

  void _useImage(ui.Image image, double top) {
    final recorder = ui.PictureRecorder();
    final dest = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
    Canvas(recorder)
      ..scale(1 / ratio)
      ..drawImageRect(image, dest.shift(Offset(0, top)), dest, _pixels);
    _picture.dispose();
    _picture = recorder.endRecording();
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    _batch._flush();
    builder.addPicture(offset, _picture);
  }

  @override
  void dispose() {
    _batch._pending.remove(this);
    _picture.dispose();
    super.dispose();
  }
}
