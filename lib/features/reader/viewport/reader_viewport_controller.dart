import 'package:flutter/foundation.dart' show VoidCallback;

typedef ReaderViewportDeltaCommand = Future<bool> Function(double delta);

/// 翻一頁。[isWanted] 是下命令的一方還要不要這一下（自動翻頁暫停、停了
/// 就不要）：翻頁要等正文排好時，等的期間不成立就不翻。
typedef ReaderViewportPageCommand = Future<bool> Function({
  bool Function()? isWanted,
});
typedef ReaderViewportSettleCommand = Future<void> Function();

/// 回傳是否真的取消了什麼。
typedef ReaderViewportDismissCommand = bool Function();

typedef ReaderViewportEnsureRangeCommand = Future<bool> Function({
  required int chapterIndex,
  required int startCharOffset,
  required int endCharOffset,
});

class ReaderViewportController {
  ReaderViewportDeltaCommand? scrollBy;
  ReaderViewportDeltaCommand? continuousScrollBy;
  ReaderViewportPageCommand? moveToNextPage;
  ReaderViewportPageCommand? moveToPrevPage;
  ReaderViewportSettleCommand? settleScroll;
  ReaderViewportEnsureRangeCommand? ensureCharRangeVisible;
  ReaderViewportDismissCommand? dismissSelection;

  /// 記下畫面上這一頁，下次開這本書時骨架照它畫。離開閱讀器時在返回動畫
  /// 開始前呼叫，不留到返回動畫最後一幀拆閱讀頁時才做。
  VoidCallback? rememberPage;

  /// 紙正蓋著正文（淡入中、蓋滿，或排好後掀紙前的預留停頓）：這時正文不接
  /// 移動命令，自動捲動等紙掀開，不當成到了書尾。
  bool Function()? isTextCovered;
}
