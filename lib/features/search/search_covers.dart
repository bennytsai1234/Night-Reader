import 'package:flutter/foundation.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';

import 'search_model.dart' show searchResultIdentity;

/// 一次搜尋裡每張卡用哪一張封面。
///
/// 同一本書常有好幾個書源給封面，代表來源又會隨搜尋更換；先顯示成功的那張
/// 就固定下來，不跟著代表來源換。載不到的換下一個書源的，一張（網址加
/// 書源）在同一次搜尋裡只試一次，全部載不到才畫預設封面。
///
/// 卡片照 [searchResultIdentity] 辨認。變了就通知，畫面上的列各自重畫封面。
class SearchCovers extends ChangeNotifier {
  /// 每張卡已經顯示成功的那張。
  final Map<String, CoverRef> _pinned = {};

  /// 每張卡正在載的那張：還沒結果前不換別張。
  final Map<String, CoverRef> _loading = {};

  final Set<CoverRef> _shown = {};
  final Set<CoverRef> _failed = {};

  /// 讀者在書籍詳情裡選的封面，優先於固定的那張。
  final Map<String, CoverRef> _chosen = {};

  /// 書籍詳情讀到的封面：搜尋結果沒有封面、或都載不到時才用。
  final Map<String, CoverRef> _fromDetail = {};

  /// [card] 現在要畫的封面；null 是預設封面。
  CoverRef? of(SearchBook card) {
    final id = searchResultIdentity(card);
    if (_chosen[id] case final chosen?) return chosen;
    final candidates = card.covers.isEmpty ? [?card.cover] : card.covers;
    for (final kept in [_pinned[id], _loading[id]]) {
      // 給圖的書源不在這張卡裡了（被隱藏、分到別張卡）就不再用它的圖。
      if (kept != null && candidates.contains(kept)) return kept;
    }
    // 卡片補上作者後身分會變：這張卡裡已經顯示過的那張接著用。
    final next =
        candidates.where(_shown.contains).firstOrNull ??
        candidates.where((cover) => !_failed.contains(cover)).firstOrNull;
    if (next == null) return _fromDetail[id];
    return _loading[id] = next;
  }

  /// [card] 的封面 [cover] 畫出來了。
  void shown(SearchBook card, CoverRef cover) {
    final id = searchResultIdentity(card);
    if (_loading[id] != cover) return;
    _loading.remove(id);
    _pinned[id] = cover;
    _shown.add(cover);
  }

  /// [cover] 載不到：用它的卡都換下一張。
  void failed(CoverRef cover) {
    if (!_failed.add(cover)) return;
    bool same(String _, CoverRef value) => value == cover;
    _pinned.removeWhere(same);
    _loading.removeWhere(same);
    _fromDetail.removeWhere(same);
    _shown.remove(cover);
    notifyListeners();
  }

  /// 身分是 [id] 的卡在書籍詳情裡的封面（[BookCoverEvent]）。
  void adopt(String id, BookCoverEvent event) {
    final cover = event.cover.isEmpty
        ? null
        : (url: event.cover, origin: event.origin);
    final before = (_chosen[id], _fromDetail[id]);
    if (event.chosen && cover != null) {
      _chosen[id] = cover;
    } else {
      _chosen.remove(id);
      if (cover != null) _fromDetail[id] = cover;
    }
    if (before != (_chosen[id], _fromDetail[id])) notifyListeners();
  }
}
