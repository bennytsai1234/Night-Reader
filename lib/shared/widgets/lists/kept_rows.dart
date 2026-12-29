import 'package:flutter/widgets.dart';

/// 清單各列上次建好的元件：內容沒變的列給同一個元件，不跟著清單重建。
///
/// 選分組、勾篩選這類操作常在同一格換掉底下的清單、收起面板，其實只有一兩
/// 列的樣子變了。放在 State 裡，列的回呼只能用 State 的 context 與最新狀態。
///
/// 換主題、換字級時，列在自己的 `build` 裡讀的（`Theme.of`、
/// `MediaQuery.textScalerOf`）照常更新；在外層先讀好、帶進列裡的值（例如主題
/// 色）要放進 [of] 的 `content`，不然會停在舊的。
class KeptRows {
  final Map<Object, (Object, Widget)> _rows = {};

  /// [id] 認得是哪一列；[content] 是這一列照著畫的全部內容，用值比較
  /// （record），不一樣才呼叫 [build]。
  Widget of(Object id, Object content, Widget Function() build) {
    final last = _rows[id];
    if (last != null && last.$1 == content) return last.$2;
    final row = build();
    _rows[id] = (content, row);
    return row;
  }
}
