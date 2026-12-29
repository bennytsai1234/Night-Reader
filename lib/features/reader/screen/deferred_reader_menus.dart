import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_layout.dart';

/// 上下選單與亮度條等 [ready] 才建，一格建一塊，不擠在同一格；還沒建好就叫出選單（[controlsVisible]
/// 變成開著）時當下建。選單的滑入照建好時的開關起步，所以交給選單的開關
/// （[builder] 的參數）在當下建的那一幀還是收著，下一幀才打開，照常滑入。
class DeferredReaderMenus extends StatefulWidget {
  const DeferredReaderMenus({
    super.key,
    required this.ready,
    required this.controlsVisible,
    required this.builder,
    this.onHidden,
  });

  final ValueListenable<bool> ready;
  final ValueListenable<bool> controlsVisible;

  /// 第二個參數交給 [ReaderMenuLayout.built]。
  final Widget Function(
    ValueListenable<bool> controlsVisible,
    ValueListenable<int> built,
  )
  builder;

  /// 當下建的選單在打開前又收起：選單沒滑進來，不會有收起動畫播完的那一下，
  /// 這裡代為通知。
  final VoidCallback? onHidden;

  @override
  State<DeferredReaderMenus> createState() => _DeferredReaderMenusState();
}

class _DeferredReaderMenusState extends State<DeferredReaderMenus> {
  /// 選單自己聽的開關：建好後跟著 [DeferredReaderMenus.controlsVisible]。
  late final ValueNotifier<bool> _visible = ValueNotifier(false);

  /// 建到第幾塊；0 是還沒開始建。
  final ValueNotifier<int> _built = ValueNotifier(0);

  /// 當下建的選單還等著下一幀才打開。
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    widget.ready.addListener(_onChanged);
    widget.controlsVisible.addListener(_onChanged);
    if (widget.ready.value) {
      // 一開始就能建：三塊一起建。
      _built.value = ReaderMenuLayout.pieces;
      _visible.value = widget.controlsVisible.value;
    } else {
      _sync();
    }
  }

  @override
  void didUpdateWidget(DeferredReaderMenus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ready != widget.ready) {
      oldWidget.ready.removeListener(_onChanged);
      widget.ready.addListener(_onChanged);
    }
    if (oldWidget.controlsVisible != widget.controlsVisible) {
      oldWidget.controlsVisible.removeListener(_onChanged);
      widget.controlsVisible.addListener(_onChanged);
    }
    _sync();
  }

  @override
  void dispose() {
    widget.ready.removeListener(_onChanged);
    widget.controlsVisible.removeListener(_onChanged);
    _visible.dispose();
    _built.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (_sync()) setState(() {});
  }

  /// 照兩個開關更新；回傳這一次是不是剛決定要建（要重建）。
  bool _sync() {
    final visible = widget.controlsVisible.value;
    final started = _built.value > 0;
    if (!started && !visible) {
      if (!widget.ready.value) return false;
      _built.value = 1;
      _buildNextPiece();
      return true;
    }
    if (visible && _built.value < ReaderMenuLayout.pieces) {
      _built.value = ReaderMenuLayout.pieces;
      _openNextFrame();
      return !started;
    }
    if (!_opening) _visible.value = visible;
    return false;
  }

  /// 這一格畫完再建下一塊。
  void _buildNextPiece() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted || _built.value >= ReaderMenuLayout.pieces) return;
        _built.value++;
        _buildNextPiece();
      })
      ..ensureVisualUpdate();
  }

  /// 選單在這一幀收著建好，下一幀才照開關打開、開始滑入。
  void _openNextFrame() {
    _opening = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _opening = false;
        if (!mounted) return;
        final visible = widget.controlsVisible.value;
        _visible.value = visible;
        if (!visible) widget.onHidden?.call();
      })
      ..ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    if (_built.value == 0) return const SizedBox.shrink();
    return widget.builder(_visible, _built);
  }
}
