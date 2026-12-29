import 'package:flutter/foundation.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';

import 'search_model.dart';

/// 搜尋圖要仍是該筆的候選。詳情圖不在候選裡，只要原始書仍在就可沿用。
typedef _Source = ({SearchEntryId? book, CoverRef? candidate});

/// 同一次搜尋先顯示成功的圖就固定下來。代表書、作者與分組都可能變，
/// 所以記在給圖的原始結果上。失敗的圖照網址加書源去重，每輪只試一次。
class SearchCovers extends ChangeNotifier {
  final _pinned = <_Source, CoverRef>{};
  final _loading = <_Source, CoverRef>{};
  final _failed = <CoverRef>{};
  final _chosen = <SearchEntryId, CoverRef>{};
  final _fromDetail = <SearchEntryId, CoverRef>{};

  // 點開時卡上的手選圖和它所屬的原書。不把本機路徑寫入書單、傳給網站，
  // 也不因外面單獨傳來一個 local:// 網址就把它當成讀者的選擇。
  static final _openedChoice = Expando<({SearchBook owner, CoverRef cover})>();

  void rememberChoice(SearchBook card, CoverRef? shown) {
    _openedChoice[card] = null;
    if (shown == null || !shown.url.startsWith('local://') || _chosen.isEmpty) {
      return;
    }
    for (final member in searchResultMembers(card) ?? const <SearchBook>[]) {
      if (member.origin == shown.origin &&
          _chosen[searchEntryId(member)] == shown) {
        _openedChoice[card] = (owner: member, cover: shown);
        return;
      }
    }
  }

  static SearchBook? takeChosenOwner(SearchBook card, CoverRef shown) {
    final choice = _openedChoice[card];
    _openedChoice[card] = null;
    return choice?.cover == shown ? choice?.owner : null;
  }

  // 直接交來的合併卡沒有逐筆結果，只能核對分組與提供者。搜尋引擎產生的
  // 卡一律從原始結果取身分，不會因為同書源還有另一本就沿用舊圖。
  final _reported = <String, SearchEntryId>{};

  /// 搜尋每次重組都產生新卡。只為畫到的卡整理一次候選，重畫與載入回報
  /// 沿用同一份對應；選圖、載入失敗與手動變更仍在每次顯示時判斷。
  final _byCard = Expando<List<_Source>>();

  List<_Source> _sources(SearchBook card) {
    if (_byCard[card] case final sources?) return sources;
    final members = searchResultMembers(card);
    final candidates = card.covers.isEmpty ? [?card.cover] : card.covers;
    if (members == null) {
      return [
        for (final cover in candidates)
          if (card.origins.contains(cover.origin))
            (book: null, candidate: cover),
        (book: searchEntryId(card), candidate: null),
        if (_reported[searchResultIdentity(card)] case final book?
            when card.origins.contains(book.origin))
          (book: book, candidate: null),
      ];
    }

    // 同一張圖可能有幾筆都提供。保留每一筆，否則後到的會蓋掉先畫出的那筆。
    final providers = <CoverRef, List<SearchEntryId>>{};
    final details = <_Source>[];
    for (final member in members) {
      final book = searchEntryId(member);
      if (member.cover case final cover? when cover.origin == book.origin) {
        (providers[cover] ??= []).add(book);
      }
      details.add((book: book, candidate: null));
    }
    return _byCard[card] = [
      for (final cover in candidates)
        for (final book in providers[cover] ?? const <SearchEntryId>[])
          (book: book, candidate: cover),
      ...details,
    ];
  }

  /// [card] 現在要畫的封面；null 是預設封面。
  /// [tooLarge] 由這一列記錄，不影響其他格子或下次用不同尺寸顯示。
  CoverRef? of(SearchBook card, {Set<CoverRef> tooLarge = const {}}) {
    final sources = _sources(card);
    for (final source in sources) {
      if (_chosen[source.book] case final chosen?
          when !tooLarge.contains(chosen)) {
        return chosen;
      }
    }
    // 詳情也可能又回報剛存好的本機檔，不因此更換畫面上的圖。
    for (final kept in [_pinned, _loading]) {
      for (final source in sources) {
        if (kept[source] case final cover? when !tooLarge.contains(cover)) {
          return cover;
        }
      }
    }
    for (final source in sources) {
      final next = source.candidate ?? _fromDetail[source.book];
      if (next != null && !_failed.contains(next) && !tooLarge.contains(next)) {
        return _loading[source] = next;
      }
    }
    return null;
  }

  /// [card] 的封面 [cover] 畫出來了。
  void shown(SearchBook card, CoverRef cover) {
    for (final source in _sources(card)) {
      if (_loading[source] != cover) continue;
      _loading.remove(source);
      _pinned[source] = cover;
      return;
    }
  }

  /// [cover] 載不到：用它的卡都換下一張。
  void failed(CoverRef cover) {
    if (!_failed.add(cover)) return;
    bool same(Object _, CoverRef value) => value == cover;
    _chosen.removeWhere(same);
    _pinned.removeWhere(same);
    _loading.removeWhere(same);
    _fromDetail.removeWhere(same);
    notifyListeners();
  }

  /// 隱藏前的自動選圖不能在放回後搶走已經畫出的另一張。
  void forgetHidden(List<SearchBook> hidden) {
    if (hidden.isEmpty) return;
    final removed = hidden.map(searchEntryId).toSet();
    _loading.removeWhere((source, _) => removed.contains(source.book));
    _pinned.removeWhere((source, _) => removed.contains(source.book));
    for (final book in removed) {
      _fromDetail.remove(book);
    }
  }

  /// 詳情回報的是點開時的原始書，沒有獨立連結時也能認回同一筆。
  void adopt(
    String id,
    BookCoverEvent event, {
    SearchEntryId? original,
    SearchBook? card,
  }) {
    final book =
        original ??
        (
          origin: event.origin,
          identity: event.bookUrl.isEmpty ? id : event.bookUrl.trim(),
        );
    if (card == null) _reported[id] = book;
    final cover = event.cover.isEmpty
        ? null
        : (url: event.cover, origin: event.origin);
    final before = (_chosen[book], _fromDetail[book]);
    // 換代表後重開詳情，手選或恢復預設都取代這張卡原本的選擇。
    var cleared = false;
    if (card != null &&
        _chosen.isNotEmpty &&
        (event.changed || event.chosen || cover == null)) {
      for (final member in searchResultMembers(card) ?? [card]) {
        final other = searchEntryId(member);
        if (other != book && _chosen.remove(other) != null) cleared = true;
      }
    }
    if (event.chosen && cover != null) {
      _chosen[book] = cover;
    } else {
      if (event.changed || cover == null) _chosen.remove(book);
      if (cover != null) _fromDetail[book] = cover;
    }
    if (cleared || before != (_chosen[book], _fromDetail[book])) {
      notifyListeners();
    }
  }
}
