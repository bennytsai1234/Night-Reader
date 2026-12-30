import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 清單畫面外預先建好的那幾列什麼時候建。平常照 Flutter 預設；整批換內容或
/// 頁面正在滑入時先不建，這幾格只建看得到的列。
///
/// 會從畫面內滑到畫面外的列（搜尋結果重排）不能用：那一列沒建就沒有滑出去
/// 的過程。
class OffscreenRows extends ChangeNotifier {
  bool _held = false;
  int _generation = 0;
  bool _disposed = false;

  /// 現在給清單的預留範圍；null 是 Flutter 預設。
  ScrollCacheExtent? get extent =>
      _held ? const ScrollCacheExtent.pixels(0) : null;

  /// 清單接下來這一格換掉整批內容：畫面外的列留到下一格。
  void holdForThisFrame() => holdUntil(SchedulerBinding.instance.endOfFrame);

  /// 到 [ready] 為止不建畫面外的列；再叫一次以後一次為準。
  void holdUntil(Future<void> ready) {
    final generation = ++_generation;
    _set(held: true);
    ready.then((_) {
      if (!_disposed && generation == _generation) _set(held: false);
    });
  }

  void _set({required bool held}) {
    if (_held == held) return;
    _held = held;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// 畫面外的列照 [offscreen] 建的清單。只有捲動範圍重新排版，列都不重建。
class OffscreenRowsListView extends ListView {
  OffscreenRowsListView({
    super.key,
    required this.offscreen,
    super.controller,
    super.keyboardDismissBehavior,
    super.padding,
    super.children,
  });

  OffscreenRowsListView.builder({
    super.key,
    required this.offscreen,
    super.controller,
    super.padding,
    required super.itemBuilder,
    super.findChildIndexCallback,
    super.itemCount,
  }) : super.builder();

  final OffscreenRows offscreen;

  @override
  Widget buildViewport(
    BuildContext context,
    ViewportOffset offset,
    AxisDirection axisDirection,
    List<Widget> slivers,
  ) => ListenableBuilder(
    listenable: offscreen,
    builder: (_, _) => Viewport(
      axisDirection: axisDirection,
      offset: offset,
      slivers: slivers,
      clipBehavior: clipBehavior,
      scrollCacheExtent: offscreen.extent,
    ),
  );
}
