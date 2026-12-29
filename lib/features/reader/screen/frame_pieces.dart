import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';

/// 一個畫面分成 [total] 塊，一格建一塊，不擠在同一格（ADR 0029）。值是建到
/// 第幾塊，0 是還沒開始；每一塊用 [FramePiece] 包起來。
class FramePieces extends ValueNotifier<int> {
  FramePieces(this.total) : super(0);

  final int total;

  bool _running = false;
  bool _disposed = false;

  bool get done => value >= total;

  /// 從下一格起一格建一塊，建完為止。
  void start() {
    if (_running || done) return;
    _running = true;
    _next();
  }

  /// 頁面剛推入、還沒露出來時 [start]；開 App 就在這一頁，或系統關閉動畫時
  /// 一起建。在頁面的 `didChangeDependencies` 呼叫，只有第一次有用。
  void enter(BuildContext context) {
    if (_running || done) return;
    final route = pageRouteOf(context);
    final entering =
        route != null &&
        (route.offstage || (route.animation?.isAnimating ?? false));
    if (entering && !MediaQuery.disableAnimationsOf(context)) {
      start();
    } else {
      finish();
    }
  }

  /// 剩下的現在一起建。
  void finish() => value = total;

  void _next() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (_disposed || done) return;
        value++;
        if (!done) _next();
      })
      ..ensureVisualUpdate();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// 畫面的第 [index] 塊：[built] 數到它才建 [child]，沒輪到的先不建；別塊
/// 輪到時不重建它。[built] 為 null 時直接建。
class FramePiece extends StatelessWidget {
  const FramePiece({
    super.key,
    required this.index,
    required this.built,
    required this.child,
  });

  final int index;
  final ValueListenable<int>? built;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final built = this.built;
    if (built == null) return child;
    return ValueListenableBuilder<int>(
      valueListenable: built,
      builder: (_, count, child) =>
          count >= index ? child! : const SizedBox.shrink(),
      child: child,
    );
  }
}
