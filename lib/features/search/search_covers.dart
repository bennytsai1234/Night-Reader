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
  /// [tooLarge] 由這一列記錄，不影響其他格子或下次用不同尺寸顯示。
  CoverRef? of(SearchBook card, {Set<CoverRef> tooLarge = const {}}) {
    final id = searchResultIdentity(card);
    if (_chosen[id] case final chosen? when !tooLarge.contains(chosen)) {
      return chosen;
    }
    // 搜尋和詳情的圖一起挑。無論哪裡給的，只要畫出來過、來源仍在這張卡
    // 就沿用。詳情可能又回報了剛存好的本機檔，不因此更換畫面上的圖。
    final candidates = card.covers.isEmpty ? [?card.cover] : card.covers;
    bool available(CoverRef cover) =>
        card.origins.contains(cover.origin) &&
        !_failed.contains(cover) &&
        !tooLarge.contains(cover);
    for (final kept in [_pinned[id], _loading[id]]) {
      if (kept != null && available(kept)) return kept;
    }
    _pinned.remove(id);
    _loading.remove(id);
    // 卡片補上作者後身分會變：這張卡裡已經顯示過的那張接著用。
    final detail = _fromDetail[id];
    final next =
        candidates
            .where((c) => _shown.contains(c) && available(c))
            .firstOrNull ??
        candidates.where(available).firstOrNull ??
        (detail != null && available(detail) ? detail : null);
    if (next == null) return null;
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
    _chosen.removeWhere(same);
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
      if (event.changed || cover == null) _chosen.remove(id);
      if (cover != null) _fromDetail[id] = cover;
    }
    if (before != (_chosen[id], _fromDetail[id])) notifyListeners();
  }
}
