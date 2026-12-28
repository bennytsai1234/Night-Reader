import 'package:flutter/foundation.dart' show VoidCallback;

typedef ReaderViewportDeltaCommand = Future<bool> Function(double delta);

typedef ReaderViewportPageCommand = Future<bool> Function();
typedef ReaderViewportSettleCommand = Future<void> Function();

/// 回傳是否真的取消了什麼。
typedef ReaderViewportDismissCommand = bool Function();

typedef ReaderViewportEnsureRangeCommand = Future<bool> Function({
  required int chapterIndex,
  required int startCharOffset,
  required int endCharOffset,
});

/// 畫面上一章裡連續看得到的字：[start]～[end] 是 `displayText` 的位置。
typedef ReaderVisibleText = ({
  int chapterIndex,
  String contentHash,
  int start,
  int end,
});

class ReaderViewportController {
  /// 回傳是否繼續捲動。等待下一章時本幀停在原處，後續幀依原速續捲。
  ReaderViewportDeltaCommand? continuousScrollBy;
  ReaderViewportPageCommand? moveToNextPage;
  ReaderViewportPageCommand? moveToPrevPage;
  ReaderViewportSettleCommand? settleScroll;
  ReaderViewportEnsureRangeCommand? ensureCharRangeVisible;
  ReaderViewportDismissCommand? dismissSelection;

  /// 確定離開時先停住正文，記下這一頁供下次開書使用，再由閱讀頁存進度。
  VoidCallback? prepareForExit;

  /// 紙正蓋著正文（淡入中、蓋滿，或排好後掀紙前的預留停頓）：這時正文不接
  /// 移動命令，自動捲動等紙掀開，不當成到了書尾。
  bool Function()? isTextCovered;

  /// 現在畫面上整行看得到的字，一章一段；紙蓋著或還沒排好時是空的。
  List<ReaderVisibleText> Function()? visibleText;
}
