import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart' show PipelineOwner;

import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/illustration/illustration_images.dart';
import 'package:night_reader/features/reader/text_view/measure/measurement_store.dart';
import 'package:night_reader/features/reader/text_view/paragraph/paragraph_cache.dart';

import 'repeated_line_fade.dart';

final class CachedBlockWidget extends LeafRenderObjectWidget {
  const CachedBlockWidget({
    super.key,
    required this.blockKey,
    required this.epoch,
    required this.namespace,
    required this.measurementStore,
    required this.paragraphCache,
    this.lineFade,
    this.textColor = const Color(0xFF000000),
  });

  final BlockKey blockKey;
  final LayoutEpoch epoch;
  final MeasurementNamespace namespace;
  final MeasurementStore measurementStore;
  final ParagraphCache paragraphCache;

  /// 期望的文字色。烘色一致時 paint 直繪（零離屏）；主題切換的過渡幀
  /// 以 colorFilter tint 舊 Paragraph，待 pump 以新色重建後收斂。
  /// 色不影響幾何——metrics 與 epoch 皆不失效。
  final Color textColor;
  final RepeatedLineFade? lineFade;

  @override
  RenderCachedBlock createRenderObject(BuildContext context) {
    return RenderCachedBlock(
      blockKey: blockKey,
      epoch: epoch,
      namespace: namespace,
      measurementStore: measurementStore,
      paragraphCache: paragraphCache,
      lineFade: lineFade,
      textColor: textColor,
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
      ..lineFade = lineFade
      ..textColor = textColor;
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
    this._lineFade,
  });

  BlockKey _blockKey;
  LayoutEpoch _epoch;
  MeasurementNamespace _namespace;
  MeasurementStore _measurementStore;
  ParagraphCache _paragraphCache;
  Color _textColor;
  RepeatedLineFade? _lineFade;

  set lineFade(RepeatedLineFade? value) {
    if (value == _lineFade) return;
    if (attached) _lineFade?.removeListener(_fadeChanged);
    _lineFade = value;
    if (attached) _lineFade?.addListener(_fadeChanged);
    markNeedsPaint();
  }

  void _fadeChanged() {
    if (_lineFade?.bandOf(_blockKey) != null) markNeedsPaint();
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
    _lineFade?.addListener(_fadeChanged);
    _retainParagraph();
  }

  @override
  void detach() {
    _lineFade?.removeListener(_fadeChanged);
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

    // 相鄰區塊可共用同一段落，只畫出索引分配給本區塊的範圍。
    final paragraphOffset = offset - Offset(0, entry.localTop);
    canvas.save();
    canvas.clipRect(offset & size);
    final fade = _lineFade;
    final band = fade != null && !fade.isCompleted
        ? fade.bandOf(_blockKey)?.shift(offset)
        : null;
    if (entry.matches(_textColor)) {
      _paintText(canvas, entry.paragraph, paragraphOffset, band);
    } else {
      // emoji 有自己的顏色，不染，照原樣另外畫。
      final emoji = entry.emoji?.shift(paragraphOffset);
      canvas.save();
      if (emoji != null) {
        final others = Path.combine(
          PathOperation.difference,
          Path()..addRect(offset & size),
          emoji,
        );
        canvas.clipPath(others, doAntiAlias: false);
      }
      canvas.saveLayer(
        offset & size,
        Paint()..colorFilter = ColorFilter.mode(_textColor, BlendMode.srcIn),
      );
      _paintText(canvas, entry.paragraph, paragraphOffset, band);
      canvas.restore();
      canvas.restore();
      if (emoji != null) {
        canvas.save();
        canvas.clipPath(emoji, doAntiAlias: false);
        _paintText(canvas, entry.paragraph, paragraphOffset, band);
        canvas.restore();
      }
    }
    canvas.restore();
  }

  /// 畫整段字；[band] 那一行照 [_lineFade] 淡入。
  void _paintText(
    Canvas canvas,
    ui.Paragraph paragraph,
    Offset paragraphOffset,
    Rect? band,
  ) {
    if (band != null) {
      // 其他行仍直接畫。整段一起進透明圖層再合成，沒淡的行也會有取整色差。
      canvas.save();
      canvas.clipRect(band, clipOp: ui.ClipOp.difference, doAntiAlias: false);
      canvas.drawParagraph(paragraph, paragraphOffset);
      canvas.restore();
      canvas.clipRect(band, doAntiAlias: false);
      canvas.saveLayer(
        band,
        Paint()
          ..color = const Color(0xFF000000)
              .withValues(alpha: _lineFade!.opacity),
      );
    }
    canvas.drawParagraph(paragraph, paragraphOffset);
    if (band != null) canvas.restore();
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
