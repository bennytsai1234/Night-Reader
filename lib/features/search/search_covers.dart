import 'package:flutter/foundation.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';

import 'search_model.dart';

/// 搜尋圖要仍是該筆的候選。詳情圖不在候選裡，只要原始書仍在就可沿用。
typedef _Source = ({SearchEntryId? book, CoverRef? candidate});

/// 一筆原始結果（沒有逐筆結果的卡是 null）記下的圖。
class _Kept {
  /// 讀者自己選的。
  CoverRef? chosen;

  /// 書籍詳情讀到的。
  CoverRef? fromDetail;

  /// 畫出來固定下來的，與正在載的；鍵是它當時的候選。
  final pinned = <CoverRef?, CoverRef>{};
  final loading = <CoverRef?, CoverRef>{};
}

/// 同一次搜尋先顯示成功的圖就固定下來。代表書、作者與分組都可能變，
/// 所以記在給圖的原始結果上。失敗的圖照網址加書源去重，每輪只試一次。
class SearchCovers extends ChangeNotifier {
  final _kept = <SearchEntryId?, _Kept>{};
  final _failed = <CoverRef>{};

  _Kept _keep(SearchEntryId? book) => _kept[book] ??= _Kept();

  // 點開時卡上的手選圖和它所屬的原書。不把本機路徑寫入書單、傳給網站，
  // 也不因外面單獨傳來一個 local:// 網址就把它當成讀者的選擇。
  static final _openedChoice = Expando<({SearchBook owner, CoverRef cover})>();

  void rememberChoice(SearchBook card, CoverRef? shown) {
    _openedChoice[card] = null;
    if (shown == null || !shown.url.startsWith('local://')) return;
    for (final member in searchResultMembers(card) ?? const <SearchBook>[]) {
      if (member.origin == shown.origin &&
          _kept[searchEntryId(member)]?.chosen == shown) {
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
    final candidates = _candidates(card);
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

  static List<CoverRef> _candidates(SearchBook card) =>
      card.covers.isEmpty ? [?card.cover] : card.covers;

  /// [card] 記過圖的候選，先後同 [_sources]。
  ///
  /// 一張卡可能合了幾百個書源，每來一批結果又換一張新卡；記過圖的多半只有
  /// 畫過的那一筆。只有一筆時直接給它的，不必把全部候選排出來。
  List<_Source> _recorded(SearchBook card) {
    final members = searchResultMembers(card);
    if (members == null) return _sources(card);
    SearchEntryId? only;
    for (final member in members) {
      final book = searchEntryId(member);
      if (book == only || !_kept.containsKey(book)) continue;
      if (only != null) return _sources(card);
      only = book;
    }
    if (only == null) return const [];
    final own = {
      for (final member in members)
        if (member.origin == only.origin && searchEntryId(member) == only)
          if (member.cover case final cover? when cover.origin == only.origin)
            cover,
    };
    return [
      if (own.isNotEmpty)
        for (final cover in _candidates(card))
          if (own.contains(cover)) (book: only, candidate: cover),
      (book: only, candidate: null),
    ];
  }

  /// 還沒記過圖的 [card] 用哪一張：照候選的先後取第一張能用的，都不行才用
  /// 詳情讀到的。
  (_Source, CoverRef)? _firstUsable(SearchBook card, Set<CoverRef> tooLarge) {
    bool usable(CoverRef cover) =>
        !_failed.contains(cover) && !tooLarge.contains(cover);
    final members = searchResultMembers(card);
    if (members == null) {
      for (final source in _sources(card)) {
        final next = source.candidate ?? _kept[source.book]?.fromDetail;
        if (next != null && usable(next)) return (source, next);
      }
      return null;
    }
    for (final cover in _candidates(card)) {
      if (!usable(cover)) continue;
      for (final member in members) {
        if (member.origin == cover.origin && member.cover == cover) {
          return ((book: searchEntryId(member), candidate: cover), cover);
        }
      }
    }
    for (final member in members) {
      final book = searchEntryId(member);
      if (_kept[book]?.fromDetail case final cover? when usable(cover)) {
        return ((book: book, candidate: null), cover);
      }
    }
    return null;
  }

  /// [card] 現在要畫的封面；null 是預設封面。
  /// [tooLarge] 由這一列記錄，不影響其他格子或下次用不同尺寸顯示。
  CoverRef? of(SearchBook card, {Set<CoverRef> tooLarge = const {}}) {
    final recorded = _recorded(card);
    for (final source in recorded) {
      if (_kept[source.book]?.chosen case final chosen?
          when !tooLarge.contains(chosen)) {
        return chosen;
      }
    }
    // 詳情也可能又回報剛存好的本機檔，不因此更換畫面上的圖。
    for (final imagesOf in [(_Kept k) => k.pinned, (_Kept k) => k.loading]) {
      for (final source in recorded) {
        final kept = _kept[source.book];
        if (kept == null) continue;
        if (imagesOf(kept)[source.candidate] case final cover?
            when !tooLarge.contains(cover)) {
          return cover;
        }
      }
    }
    final next = _firstUsable(card, tooLarge);
    if (next == null) return null;
    final (source, cover) = next;
    return _keep(source.book).loading[source.candidate] = cover;
  }

  /// [card] 的封面 [cover] 畫出來了。
  void shown(SearchBook card, CoverRef cover) {
    for (final source in _recorded(card)) {
      final kept = _kept[source.book];
      if (kept == null || kept.loading[source.candidate] != cover) continue;
      kept.loading.remove(source.candidate);
      kept.pinned[source.candidate] = cover;
      return;
    }
  }

  /// [cover] 載不到：用它的卡都換下一張。
  void failed(CoverRef cover) {
    if (!_failed.add(cover)) return;
    bool same(CoverRef? _, CoverRef value) => value == cover;
    for (final kept in _kept.values) {
      if (kept.chosen == cover) kept.chosen = null;
      if (kept.fromDetail == cover) kept.fromDetail = null;
      kept.pinned.removeWhere(same);
      kept.loading.removeWhere(same);
    }
    notifyListeners();
  }

  /// 隱藏前的自動選圖不能在放回後搶走已經畫出的另一張。
  void forgetHidden(List<SearchBook> hidden) {
    for (final book in hidden) {
      final kept = _kept[searchEntryId(book)];
      if (kept == null) continue;
      kept.fromDetail = null;
      kept.pinned.clear();
      kept.loading.clear();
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
    final kept = _keep(book);
    final before = (kept.chosen, kept.fromDetail);
    // 換代表後重開詳情，手選或恢復預設都取代這張卡原本的選擇。
    var cleared = false;
    if (card != null && (event.changed || event.chosen || cover == null)) {
      for (final member in searchResultMembers(card) ?? [card]) {
        final other = searchEntryId(member);
        if (other == book || _kept[other]?.chosen == null) continue;
        _kept[other]!.chosen = null;
        cleared = true;
      }
    }
    if (event.chosen && cover != null) {
      kept.chosen = cover;
    } else {
      if (event.changed || cover == null) kept.chosen = null;
      if (cover != null) kept.fromDetail = cover;
    }
    if (cleared || before != (kept.chosen, kept.fromDetail)) {
      notifyListeners();
    }
  }
}
