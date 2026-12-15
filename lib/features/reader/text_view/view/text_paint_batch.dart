import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

/// 一個閱讀視窗共用一個製圖工作。畫面先沿用原始繪製指令，送出後
/// 才把仍在畫面上的文字轉成可重用的像素。製圖未完成時不再送下一批。
final class TextPaintBatch {
  TextPaintBatch() : _rasterize = _toImage;

  @visibleForTesting
  TextPaintBatch.withRasterizer(this._rasterize);

  static Future<ui.Image> _toImage(ui.Picture picture, int width, int height) =>
      picture.toImage(width, height);

  final Future<ui.Image> Function(ui.Picture, int, int) _rasterize;
  final _visible = <_TextLayer>{};
  Future<void>? _work;

  void paint(
    PaintingContext context,
    Offset offset,
    Size size,
    Offset origin,
    double ratio,
    ui.Paragraph paragraph,
    double localTop,
  ) {
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..clipRect(Offset.zero & size)
      ..drawParagraph(paragraph, Offset(0, -localTop));
    context.addLayer(
      _TextLayer(
        this,
        recorder.endRecording(),
        size,
        Offset(origin.dx % 1, origin.dy % 1),
        offset,
        ratio,
      ),
    );
  }

  void _attach(_TextLayer layer) {
    _visible.add(layer);
    _work ??= _drain();
  }

  Future<void> _drain() async {
    try {
      while (_visible.isNotEmpty) {
        // 不為快取喚醒靜止的畫面。上一批完成後，新加入的文字
        // 即使沒有重新掛載，也會在下次畫面送出時進入同一個流程。
        final frame = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) => frame.complete());
        await frame.future;
        if (_visible.isNotEmpty) await _snapshot();
      }
    } finally {
      _work = null;
    }
  }

  Future<void> _snapshot() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final parts = <(WeakReference<_TextLayer>, double)>[];
    var width = 0;
    var height = 0;
    // 原點的小數部分保留在字形裡。每塊再以整數像素排入同一張圖。
    for (final layer in _visible) {
      parts.add((WeakReference(layer), height.toDouble()));
      canvas
        ..save()
        ..translate(layer.phase.dx, height + layer.phase.dy)
        ..scale(layer.ratio)
        ..drawPicture(layer._picture)
        ..restore();
      width = math.max(width, layer.width);
      height += layer.height;
    }
    final picture = recorder.endRecording();
    ui.Image? image;
    try {
      image = await _rasterize(picture, width, height);
    } on Exception {
      // 無法配置影像時仍可用原本的文字指令。
    } finally {
      picture.dispose();
    }
    try {
      for (final (reference, top) in parts) {
        // 捲走、重排或換色後，舊圖層已從畫面移除。
        final layer = reference.target;
        if (layer == null || !_visible.remove(layer)) continue;
        layer._batch = null;
        // 引擎可能縮小超過裝置上限的圖，這時仍保留原始字形。
        if (image != null && image.width == width && image.height == height) {
          layer._useImage(image, top);
        }
      }
    } finally {
      image?.dispose();
    }
  }
}

final class _TextLayer extends Layer {
  _TextLayer(
    this._batch,
    this._picture,
    Size size,
    this.phase,
    this.offset,
    this.ratio,
  ) : width = (size.width * ratio + phase.dx).ceil(),
      height = (size.height * ratio + phase.dy).ceil();

  TextPaintBatch? _batch;
  ui.Picture _picture;
  final int width;
  final int height;
  final Offset phase;
  final Offset offset;
  final double ratio;

  static final _pixels = Paint()
    ..filterQuality = FilterQuality.none
    ..isAntiAlias = false;

  @override
  void attach(Object owner) {
    super.attach(owner);
    _batch?._attach(this);
  }

  @override
  void detach() {
    _batch?._visible.remove(this);
    super.detach();
  }

  void _useImage(ui.Image image, double top) {
    final recorder = ui.PictureRecorder();
    final dest = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
    Canvas(recorder)
      ..scale(1 / ratio)
      ..drawImageRect(
        image,
        dest.shift(Offset(0, top)),
        dest.shift(-phase),
        _pixels,
      );
    _picture.dispose();
    _picture = recorder.endRecording();
    // 等下一次真正需要更新的畫面才帶上新圖，製圖本身不要求重畫。
    markNeedsAddToScene();
  }

  @override
  void addToScene(ui.SceneBuilder builder) =>
      builder.addPicture(offset, _picture);

  @override
  void dispose() {
    _picture.dispose();
    super.dispose();
  }
}
