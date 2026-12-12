import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

/// 全螢幕看大圖（正文插圖 ADR 0050、書籍詳情的封面）：黑底、照原圖畫，
/// 可以雙指縮放；沒有放大時點一下、往下拖超過一段距離或按返回就關掉，
/// 拖的途中圖跟著手指、底色跟著變淡。
///
/// [showBackButton] 在左上角多放一顆返回鈕（封面大圖用，插圖大圖沒有）。
class ZoomableImageViewer extends StatefulWidget {
  const ZoomableImageViewer({
    super.key,
    required this.image,
    this.showBackButton = false,
  });

  final ImageProvider image;
  final bool showBackButton;

  static Route<void> route(
    ImageProvider image, {
    bool showBackButton = false,
  }) => MaterialPageRoute<void>(
    builder: (_) =>
        ZoomableImageViewer(image: image, showBackButton: showBackButton),
  );

  @override
  State<ZoomableImageViewer> createState() => _ZoomableImageViewerState();
}

class _ZoomableImageViewerState extends State<ZoomableImageViewer> {
  final TransformationController _transform = TransformationController();
  bool _zoomed = false;
  double _drag = 0;

  /// 往下拖超過畫面高度的這個比例就關掉。
  static const double _dismissFraction = 0.15;

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _onInteractionEnd(ScaleEndDetails details) {
    final zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed != _zoomed) setState(() => _zoomed = zoomed);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    setState(
      () => _drag = (_drag + details.delta.dy).clamp(0, double.infinity),
    );
  }

  void _onDragEnd(DragEndDetails details, double height) {
    final fling = (details.primaryVelocity ?? 0) > 800;
    if (_drag > height * _dismissFraction || fling) {
      Navigator.of(context).maybePop();
      return;
    }
    setState(() => _drag = 0);
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    final progress = height <= 0 ? 0.0 : (_drag / height).clamp(0.0, 1.0);
    final background = Colors.black.withValues(alpha: 1 - progress);
    return Scaffold(
      backgroundColor: background,
      extendBodyBehindAppBar: true,
      appBar: widget.showBackButton
          ? GlassNavHeader(
              readable: false,
              backgroundColor: background,
              foregroundColor: Colors.white,
            )
          : null,
      body: GestureDetector(
        onTap: () => Navigator.of(context).maybePop(),
        onVerticalDragUpdate: _zoomed ? null : _onDragUpdate,
        onVerticalDragEnd: _zoomed
            ? null
            : (details) => _onDragEnd(details, height),
        child: Transform.translate(
          offset: Offset(0, _drag),
          child: InteractiveViewer(
            transformationController: _transform,
            minScale: 1,
            maxScale: 5,
            panEnabled: _zoomed,
            onInteractionEnd: _onInteractionEnd,
            child: SizedBox.expand(
              child: Image(
                image: widget.image,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.medium,
                errorBuilder: (context, error, stackTrace) =>
                    const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
