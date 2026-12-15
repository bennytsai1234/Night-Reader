import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show PipelineOwner;
import 'package:flutter/widgets.dart';

import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/illustration/illustration_images.dart';
import 'package:night_reader/features/reader/text_view/measure/measurement_store.dart';
import 'package:night_reader/features/reader/text_view/paragraph/paragraph_cache.dart';

final class CachedBlockWidget extends LeafRenderObjectWidget {
  const CachedBlockWidget({
    super.key,
    required this.blockKey,
    required this.epoch,
    required this.namespace,
    required this.measurementStore,
    required this.paragraphCache,
    this.textColor = const Color(0xFF000000),
  });

  final BlockKey blockKey;
  final LayoutEpoch epoch;
  final MeasurementNamespace namespace;
  final MeasurementStore measurementStore;
  final ParagraphCache paragraphCache;

  /// 主題切換時先替舊段落換色，等新色段落到達。換色不影響排版。
  final Color textColor;

  @override
  RenderCachedBlock createRenderObject(BuildContext context) {
    return RenderCachedBlock(
      blockKey: blockKey,
      epoch: epoch,
      namespace: namespace,
      measurementStore: measurementStore,
      paragraphCache: paragraphCache,
      textColor: textColor,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderCachedBlock renderObject,
  ) {
    renderObject
      ..blockKey = blockKey
      ..epoch = epoch
      ..namespace = namespace
      ..measurementStore = measurementStore
      ..paragraphCache = paragraphCache
      ..textColor = textColor
      ..devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
  }
}

final class RenderCachedBlock extends RenderBox {
  RenderCachedBlock({
    required this._blockKey,
    required this._epoch,
    required this._namespace,
    required this._measurementStore,
    required this._paragraphCache,
    required this._textColor,
    required this._devicePixelRatio,
  });

  BlockKey _blockKey;
  LayoutEpoch _epoch;
  MeasurementNamespace _namespace;
  MeasurementStore _measurementStore;
  ParagraphCache _paragraphCache;
  Color _textColor;
  double _devicePixelRatio;

  set devicePixelRatio(double value) {
    if (_devicePixelRatio == value) return;
    _devicePixelRatio = value;
    markNeedsPaint();
  }

  set blockKey(BlockKey value) {
    if (_blockKey == value) return;
    _releaseParagraph();
    _blockKey = value;
    _retainParagraph();
    markNeedsLayout();
  }

  set epoch(LayoutEpoch value) {
    if (_epoch == value) return;
    _releaseParagraph();
    _epoch = value;
    _retainParagraph();
    markNeedsPaint();
  }

  set namespace(MeasurementNamespace value) {
    if (_namespace == value) return;
    _namespace = value;
    markNeedsLayout();
  }

  set measurementStore(MeasurementStore value) {
    if (identical(_measurementStore, value)) return;
    _measurementStore = value;
    markNeedsLayout();
  }

  set paragraphCache(ParagraphCache value) {
    if (identical(_paragraphCache, value)) return;
    _releaseParagraph();
    _paragraphCache = value;
    _retainParagraph();
    markNeedsPaint();
  }

  set textColor(Color value) {
    if (_textColor == value) return;
    _textColor = value;
    markNeedsPaint();
  }

  @override
  void performLayout() {
    // sliver 的 itemExtentBuilder（讀 DocumentIndex admitted metrics）已把
    // 精確高度做成 tight constraints——直接採用，不再讀 MeasurementStore：
    // epoch 換代或章節 invalidate 的過渡幀 store 可能先被清，但已放行
    // block 的座標與 extent 必須維持不變（I3）。
    final double height;
    if (constraints.hasTightHeight) {
      height = constraints.maxHeight;
    } else {
      // 非 sliver 環境（獨立測試佈局）才回退 store。
      height = _measurementStore.get(_namespace, _blockKey)?.height ?? 1.0;
    }
    final width = constraints.hasBoundedWidth ? constraints.maxWidth : 0.0;
    size = constraints.constrain(Size(width, height));
  }

  ParagraphLease? _paragraph;

  void _retainParagraph() {
    if (!attached) return;
    _paragraph = _paragraphCache.retain(
      _blockKey,
      _epoch,
      onChanged: markNeedsPaint,
    );
  }

  void _releaseParagraph() {
    _paragraph?.release();
    _paragraph = null;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _retainParagraph();
  }

  @override
  void detach() {
    _releaseParagraph();
    super.detach();
  }

  @override
  void dispose() {
    _releaseParagraph();
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final entry = _paragraph?.entry;
    if (entry == null || size.isEmpty) return;
    final canvas = context.canvas;
    final illustration = entry.illustration;
    if (illustration != null) {
      _paintIllustration(canvas, offset, illustration);
      return;
    }

    if (entry.bakedColor == _textColor) {
      _paintText(canvas, offset, entry);
      return;
    }
    // 換色中的舊段落只暫時顯示，沿用原段落套色。
    canvas.save();
    canvas.clipRect(offset & size);
    canvas.saveLayer(
      offset & size,
      Paint()..colorFilter = ColorFilter.mode(_textColor, BlendMode.srcIn),
    );
    canvas.drawParagraph(entry.paragraph, offset - Offset(0, entry.localTop));
    canvas.restore();
    canvas.restore();
  }

  static final _pixelPaint = Paint()
    ..filterQuality = FilterQuality.none
    ..isAntiAlias = false;

  // 捲動整頁只移動整數個實體像素。保留區塊原點的小數部分，讓字形
  // 落在直接畫到螢幕時的同一位置，合成時再一比一貼回原點。
  void _paintText(Canvas canvas, Offset offset, ParagraphEntry entry) {
    final ratio = _devicePixelRatio;
    final origin = localToGlobal(Offset.zero) * ratio;
    final phase = Offset(origin.dx % 1, origin.dy % 1);
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..translate(phase.dx, phase.dy)
      ..scale(ratio)
      ..clipRect(Offset.zero & size)
      ..drawParagraph(entry.paragraph, Offset(0, -entry.localTop));
    final picture = recorder.endRecording();
    try {
      final image = picture.toImageSync(
        (size.width * ratio + phase.dx).ceil(),
        (size.height * ratio + phase.dy).ceil(),
      );
      // 既有的獨立繪製層持有影像，段落更新或離開時隨層一併釋放。
      try {
        canvas
          ..save()
          ..translate(offset.dx, offset.dy)
          ..scale(1 / ratio)
          ..drawImage(image, -phase, _pixelPaint)
          ..restore();
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  }

  /// 插圖塊畫圖，照原色（ADR 0050）。圖在交給排版前已解碼好；被擠出
  /// 解碼快取的再解一次，好了才補畫。
  void _paintIllustration(
    Canvas canvas,
    Offset offset,
    IllustrationPaint illustration,
  ) {
    final images = IllustrationImages.instance;
    final box = illustration.box;
    final image = images.peek(illustration.path, box.decodeWidth);
    if (image == null) {
      images.load(illustration.path, box.decodeWidth).then((loaded) {
        if (loaded != null && attached) markNeedsPaint();
      });
      return;
    }
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      box.rect.shift(offset),
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  @override
  bool get isRepaintBoundary => true;
}
