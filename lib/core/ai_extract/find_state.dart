import 'package:night_reader/core/ai_extract/title_normalizer.dart';
import 'package:night_reader/core/models/search/search_book.dart';

enum FindPhase { confirming, searching, results }

/// 每本書在結果頁的狀態。
enum FindResultStatus {
  /// 最佳完全匹配已自動加入，或使用者從候選手動加入。
  added,

  /// 有完全匹配但不唯一，或只有部分匹配；列出候選讓使用者挑。
  needsConfirm,

  /// 沒有任何結果；可改書名重搜。
  notFound,

  /// 使用者按了結束，這本還沒搜。
  notSearched,
}

/// 單本搜尋的回傳（[match] 是最佳完全匹配；[candidates] 是這本書在書源上
/// 搜到的所有結果，給結果頁讓讀者自己挑）。
final class FindSearchOutcome {
  const FindSearchOutcome({this.match, this.candidates = const []});

  final SearchBook? match;
  final List<SearchBook> candidates;
}

/// 結果頁的一本書：書名、狀態與候選（最多 [FindState.maxCandidates] 本）。
final class FindResultEntry {
  const FindResultEntry({
    required this.title,
    required this.status,
    this.candidates = const [],
    this.addedBook,
    this.manual = false,
  });

  final String title;
  final FindResultStatus status;
  final List<SearchBook> candidates;

  /// 加入書架的那一本；狀態是 [FindResultStatus.added] 才有值。
  final SearchBook? addedBook;

  /// 使用者自己從候選挑的（不是自動加入）。
  final bool manual;

  FindResultEntry copyWith({
    String? title,
    FindResultStatus? status,
    List<SearchBook>? candidates,
    SearchBook? addedBook,
    bool? manual,
  }) => FindResultEntry(
    title: title ?? this.title,
    status: status ?? this.status,
    candidates: candidates ?? this.candidates,
    addedBook: addedBook ?? this.addedBook,
    manual: manual ?? this.manual,
  );
}

/// 以圖／文字搜書的狀態機（ADR 0095）：選輸入 → 確認書名 → 逐本搜尋 → 結果。
/// 保留不可變，方便測試與 UI 重建。
///
/// - 確認頁：每本可改可刪可加；「可能是書名」（likely）照樣列出但預設不勾選。
/// - 搜尋：最多 [start] 的 limit 本；每本最多 50 秒、同時 2 本，由 UI 層照
///   [parallel] / [perBookTimeout] 調度（這裡只管狀態與進度）。
/// - 隨時可 [stop]；已完成的仍陳列，未搜的標為 [FindResultStatus.notSearched]。
final class FindState {
  FindState._({
    required this.phase,
    required this.titles,
    required this.selected,
    required this.queue,
    required this.total,
    required this.done,
    required this.entries,
  });

  factory FindState.confirming(List<ExtractedTitle> titles) => FindState._(
    phase: FindPhase.confirming,
    titles: titles,
    selected: [
      for (final t in titles)
        if (t.confidence != 'likely') t.title,
    ],
    queue: const [],
    total: 0,
    done: 0,
    entries: const [],
  );

  final FindPhase phase;
  final List<ExtractedTitle> titles;

  /// 確認頁勾選的書名（照使用者選的順序）。
  final List<String> selected;

  /// 還沒搜的書名；搜完（或停止）後清空。
  final List<String> queue;

  /// 這次送進佇列的總本數（進度「已完成 n／N」用）。
  final int total;
  final int done;

  /// 已完成或已停止的結果，照完成順序。
  final List<FindResultEntry> entries;

  /// 已自動加入／需確認／沒找到的書名，照完成順序。
  List<String> get added => [
    for (final entry in entries)
      if (entry.status == FindResultStatus.added) entry.title,
  ];
  List<String> get needsConfirm => [
    for (final entry in entries)
      if (entry.status == FindResultStatus.needsConfirm) entry.title,
  ];
  List<String> get notFound => [
    for (final entry in entries)
      if (entry.status == FindResultStatus.notFound) entry.title,
  ];

  /// 每本最多等 50 秒、同時 2 本（ADR 0095 上限，UI 調度用）。
  static const Duration perBookTimeout = Duration(seconds: 50);
  static const int parallel = 2;
  static const int defaultLimit = 30;

  /// 相近結果最多留 20 本（方案建議值）；結果頁每組先顯示前 3 本。
  static const int maxCandidates = 20;
  static const int visibleCandidates = 3;

  FindState _copy({
    FindPhase? phase,
    List<ExtractedTitle>? titles,
    List<String>? selected,
    List<String>? queue,
    int? total,
    int? done,
    List<FindResultEntry>? entries,
  }) => FindState._(
    phase: phase ?? this.phase,
    titles: titles ?? this.titles,
    selected: selected ?? this.selected,
    queue: queue ?? this.queue,
    total: total ?? this.total,
    done: done ?? this.done,
    entries: entries ?? this.entries,
  );

  FindState toggle(String title) {
    if (phase != FindPhase.confirming) return this;
    final next = [...selected];
    if (next.contains(title)) {
      next.remove(title);
    } else {
      next.add(title);
    }
    return _copy(selected: next);
  }

  /// 確認頁「全選／全不選」。
  FindState setAllSelected(bool value) {
    if (phase != FindPhase.confirming) return this;
    return _copy(
      selected: value ? [for (final title in titles) title.title] : const [],
    );
  }

  FindState start({int? limit}) {
    if (phase != FindPhase.confirming || selected.isEmpty) return this;
    final cap = limit ?? defaultLimit;
    final queue = selected.take(cap).toList();
    return _copy(
      phase: FindPhase.searching,
      queue: queue,
      total: queue.length,
      done: 0,
      entries: const [],
    );
  }

  FindState markDone(
    String title, {
    required bool added,
    SearchBook? book,
    List<SearchBook> candidates = const [],
  }) {
    if (phase != FindPhase.searching) return this;
    final queue = [...this.queue]..remove(title);
    final capped = _capCandidates(candidates);
    final entry = FindResultEntry(
      title: title,
      status: added
          ? FindResultStatus.added
          : (capped.isEmpty
                ? FindResultStatus.notFound
                : FindResultStatus.needsConfirm),
      candidates: capped,
      addedBook: added ? book : null,
    );
    final finished = queue.isEmpty;
    return _copy(
      phase: finished ? FindPhase.results : FindPhase.searching,
      queue: queue,
      done: done + 1,
      entries: [...entries, entry],
    );
  }

  /// 使用者在結果頁從候選挑了一本加入書架：狀態改成「已加入」。
  FindState markManualAdded(String title, SearchBook book) {
    if (phase == FindPhase.confirming) return this;
    final index = entries.indexWhere((entry) => entry.title == title);
    if (index < 0 || entries[index].status == FindResultStatus.added) {
      return this;
    }
    final next = [...entries];
    next[index] = entries[index].copyWith(
      status: FindResultStatus.added,
      addedBook: book,
      manual: true,
    );
    return _copy(entries: next);
  }

  /// 「改書名重搜」：把原本那本的結果換成新書名重搜的結果，順序不動，
  /// 已完成與總數也不變。
  FindState replaceForRetry(
    String oldTitle,
    String newTitle, {
    required FindSearchOutcome outcome,
    bool added = false,
    SearchBook? book,
  }) {
    if (phase == FindPhase.confirming) return this;
    final capped = _capCandidates(outcome.candidates);
    final entry = FindResultEntry(
      title: newTitle,
      status: added
          ? FindResultStatus.added
          : (capped.isEmpty
                ? FindResultStatus.notFound
                : FindResultStatus.needsConfirm),
      candidates: capped,
      addedBook: added ? book : null,
    );
    final index = entries.indexWhere((item) => item.title == oldTitle);
    final next = [...entries];
    if (index < 0) {
      next.add(entry);
    } else {
      next[index] = entry;
    }
    final nextTitles = [
      for (final item in titles)
        if (item.title == oldTitle)
          (title: newTitle, author: item.author, confidence: item.confidence)
        else
          item,
    ];
    return _copy(titles: nextTitles, entries: next);
  }

  FindState stop() {
    if (phase != FindPhase.searching) return this;
    final skipped = [
      for (final title in queue)
        FindResultEntry(
          title: title,
          status: FindResultStatus.notSearched,
          candidates: const [],
        ),
    ];
    return _copy(
      phase: FindPhase.results,
      queue: const [],
      entries: [...entries, ...skipped],
    );
  }

  static List<SearchBook> _capCandidates(List<SearchBook> input) {
    final result = <SearchBook>[];
    final seen = <String>{};
    for (final book in input) {
      if (result.length >= maxCandidates) break;
      final key =
          '${book.origin}|${book.bookUrl}|${normalizeTitle(book.name)}|'
          '${normalizeTitle(book.author ?? '')}|${book.type}';
      if (seen.add(key)) result.add(book);
    }
    return result;
  }
}
