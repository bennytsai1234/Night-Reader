import 'package:flutter/material.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

/// 刪除、重設之後的「復原」提示（ADR 0044）：動作當下就做完，提示的「復原」
/// 把它收回來。提示照 `components.md` 的 SnackBar 規則自己收起（4 秒）。
///
/// 一個頁面（或一個來源）拿一份：上一則提示還在畫面上時又做了一次，新的
/// 一則接著寫「復原」，一次把這段時間內做的都收回來，後做的先收；不會因為
/// 換上新提示就丟掉前一筆的復原機會。提示收起後重新開始算。
///
/// 復原函式可能在頁面離開之後才被按到（提示跨頁還在），所以不要依賴頁面
/// 的狀態：照資料來源做，要動畫面時自己檢查 `mounted`。
class UndoNotice {
  final List<VoidCallback> _undos = [];
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _shown;

  /// 跳出提示。[message] 拿這則提示現在涵蓋幾次動作（第一次是 1），例如
  /// 「已刪除書籤」、「已刪除 2 個書籤」；[undo] 把這一次動作收回來。
  void show(
    BuildContext context, {
    required String Function(int count) message,
    required VoidCallback undo,
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    if (_shown == null) _undos.clear();
    _undos.add(undo);
    messenger.hideCurrentSnackBar();
    final controller = messenger.showSnackBar(
      SnackBar(
        content: UiText(message(_undos.length)),
        action: SnackBarAction(label: context.ui('復原'), onPressed: _undo),
        // 帶按鈕的提示預設不會自己收起。
        persist: false,
      ),
    );
    _shown = controller;
    controller.closed.then<void>((_) {
      if (!identical(_shown, controller)) return;
      _shown = null;
      _undos.clear();
    });
  }

  /// 離開頁面時收掉還在畫面上的提示：「復原」要動的東西跟著頁面一起沒了。
  void dismiss() {
    _undos.clear();
    _shown?.close();
    _shown = null;
  }

  void _undo() {
    final undos = _undos.reversed.toList();
    _undos.clear();
    for (final undo in undos) {
      undo();
    }
  }
}
