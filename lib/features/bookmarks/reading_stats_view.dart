import 'dart:async';
import 'dart:math' as math;

import 'package:night_reader/core/exception/user_error.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/shared/widgets/book/book_kind_mark.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/sync/read_stats_sync.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/bookmarks/reading_history.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// 閱讀紀錄頁的「統計」（`BookmarksPage`）：頂端今天、本週、總計三格，下面
/// 各書讀了多久，含有聲書的收聽時間。
class ReadingStatsView extends StatefulWidget {
  const ReadingStatsView({super.key, this.visible, this.now = DateTime.now});

  /// 留在別的分頁時只記下資料有變。切回來先畫上一次的，資料或日期變了才重讀。
  final ValueListenable<bool>? visible;
  final DateTime Function() now;

  @override
  State<ReadingStatsView> createState() => _ReadingStatsViewState();
}

typedef _Stats = ({ReadingHistory history, int today, int week});
typedef _Version = ({int local, int synced, DateTime day});

/// 最後讀好的統計和正在讀的版本，離開閱讀紀錄時一起釋放。
class _StatsMemory {
  _StatsMemory(this._changed, this._expanded);

  final VoidCallback _changed;
  _Stats? _stats;
  final ExpandableRows<String> _expanded;
  Object? _error;
  StreamSubscription<void>? _changes;
  int _local = 0;
  _Version? _loaded;
  ({_Version version, Future<void> done})? _pending;

  _Version _version(DateTime now) => (
    local: _local,
    synced: ReadStatsSync.applied.value,
    day: DateUtils.dateOnly(now),
  );

  bool current(DateTime now) => _error == null && _loaded == _version(now);

  void dispose() {
    unawaited(_changes?.cancel());
    _pending = null;
  }

  /// 讀一次統計記下來；讀不到時記下錯誤，畫面顯示載入失敗。[keepLast] 時
  /// 已經有統計就留著上一次的，只記日誌（同步後的重讀）。
  Future<void> load(DateTime now, {bool keepLast = false}) {
    final version = _version(now);
    final pending = _pending;
    if (pending != null && pending.version == version) return pending.done;
    final done = _read(now, version, keepLast);
    _pending = (version: version, done: done);
    return done;
  }

  Future<void> _read(DateTime now, _Version version, bool keepLast) async {
    try {
      final result = await _loadStats(now);
      // 快速切回或同步可能已經啟動更新的讀取，舊回覆不能覆蓋新資料。
      if (_pending?.version != version) return;
      final history = result.history;
      _expanded.retainWhere(history.earlier.containsKey);
      if ((_stats?.history.isEmpty ?? true) &&
          history.recent.isEmpty &&
          history.earlier.isNotEmpty) {
        _expanded.open(history.earlier.keys.first);
      }
      _stats = result;
      _loaded = version;
      _error = null;
    } catch (error, stackTrace) {
      if (_pending?.version != version) return;
      AppLog.e('讀取閱讀統計失敗', error: error, stackTrace: stackTrace);
      if (!keepLast || _stats == null) _error = error;
    } finally {
      if (_pending?.version == version) _pending = null;
    }
  }

  /// 這台的加上同步來的別台的（ADR 0039）。
  Future<_Stats> _loadStats(DateTime now) async {
    final dao = getIt<ReadRecordDao>();
    _changes ??= dao.watchChanges().listen((_) {
      _local++;
      _changed();
    });
    final records = await dao.getAllShow();
    final recent = await dao.recentTotals(now);
    final others = await _othersStats();
    final books = <String, BookTime>{
      for (final record in records)
        record.bookName: (
          bookName: record.bookName,
          readTime: record.readTime,
          lastRead: record.lastRead,
        ),
    };
    for (final MapEntry(key: name, value: other) in others.books.entries) {
      final mine = books[name];
      books[name] = (
        bookName: name,
        readTime: (mine?.readTime ?? 0) + other.readTime,
        lastRead: mine == null || other.lastRead > mine.lastRead
            ? other.lastRead
            : mine.lastRead,
      );
    }
    final (:today, :weekStart) = ReadRecordDao.recentDays(now);
    return (
      history: ReadingHistory(books.values, now: now),
      today: recent.today + others.secondsBetween(today, today),
      week: recent.week + others.secondsBetween(weekStart, today),
    );
  }

  /// 別台的統計讀不出來（檔壞了）就只顯示這台的。
  Future<OtherDevicesStats> _othersStats() async {
    try {
      return await ReadStatsSync.others();
    } catch (error, stackTrace) {
      // 這次只能顯示本機資料，下次切回來仍要重試。
      _local++;
      AppLog.e('讀別台的閱讀統計失敗', error: error, stackTrace: stackTrace);
      return OtherDevicesStats.empty;
    }
  }
}

class _ReadingStatsViewState extends State<ReadingStatsView>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  late final _expansion = ExpandableRows<String>(
    vsync: this,
    changed: () {
      if (mounted) setState(() {});
    },
  );
  late final _memory = _StatsMemory(_dataChanged, _expansion);
  Timer? _midnight;
  bool _foreground = true;
  bool get _visible => _foreground && (widget.visible?.value ?? true);

  /// 換頁進場還沒讀好時先畫骨架，讀好照骨架換場換上。
  bool _entering = false;

  bool _started = false;
  bool _entered = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.visible?.addListener(_refreshVisible);
    ReadStatsSync.applied.addListener(_dataChanged);
  }

  @override
  void didUpdateWidget(ReadingStatsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible == oldWidget.visible) return;
    oldWidget.visible?.removeListener(_refreshVisible);
    widget.visible?.addListener(_refreshVisible);
    _refreshVisible();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _refreshVisible();
  }

  /// 只在統計顯示時等下一個當地午夜，夏令時間換日時一天不一定是 24 小時。
  /// 背景計時可能暫停，回到前景時也核對日期。
  void _refreshVisible() {
    _midnight?.cancel();
    if (!_entered || !_visible) return;
    final now = widget.now();
    final next = DateTime(now.year, now.month, now.day + 1);
    _midnight = Timer(next.difference(now), _refreshVisible);
    if (!_memory.current(now)) unawaited(_dataChanged());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final route = pageRouteOf(context);
    _entering =
        route != null &&
        (route.offstage || !(route.animation?.isCompleted ?? true));
    // 第一次讀：換頁動畫播完才開始（ADR 0018）。
    unawaited(
      TransitionSettled.entered(context).then((_) {
        if (!mounted) return;
        _entered = true;
        _refreshVisible();
      }),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _midnight?.cancel();
    widget.visible?.removeListener(_refreshVisible);
    ReadStatsSync.applied.removeListener(_dataChanged);
    _memory.dispose();
    _expansion.dispose();
    super.dispose();
  }

  /// 重讀統計，讀完才換上（不閃載入圈）。
  Future<void> _reload({bool keepLast = false}) async {
    await _memory.load(widget.now(), keepLast: keepLast);
    if (mounted) setState(() => _retrying = false);
  }

  /// 載入失敗後按了「重試」、還在讀：錯誤畫面留著，按鈕寫「重新載入中…」。
  bool _retrying = false;

  bool _waitingForReturn = false;

  /// 資料或日期變動時，等閱讀紀錄重新露出來才讀一次。閱讀中可能連續
  /// 寫入，也不疊在換頁動畫上（ADR 0018）。
  Future<void> _dataChanged() async {
    if (_waitingForReturn || !_entered || !_visible) return;
    _waitingForReturn = true;
    await TransitionSettled.uncovered(context);
    _waitingForReturn = false;
    if (!mounted || !_visible || _memory.current(widget.now())) return;
    await _reload(keepLast: true);
  }

  static Widget? _kindMark(String recordName) {
    final kind = BookSourceKind.splitRecordName(recordName).kind;
    return BookKindMark.iconOf(kind) == null ? null : BookKindMark(kind);
  }

  /// 紀錄只有書名（漫畫、有聲帶類別前綴，ADR 0053）。書還在（書架上優先，
  /// 其次最近讀的那本）就開書籍詳情；已經移除的書找不到，改用書名搜尋。
  /// 找書與換頁動畫期間這一頁還能點，連點兩下會疊兩頁；開啟中就忽略。
  Future<void> _openBook(String bookName) async {
    if (_opening) return;
    _opening = true;
    try {
      await _pushBook(bookName);
    } finally {
      _opening = false;
    }
  }

  bool _opening = false;

  Future<void> _pushBook(String bookName) async {
    final books = await getIt<BookDao>().getByRecordName(bookName);
    if (!mounted) return;
    Book? book;
    for (final candidate in books) {
      if (book == null ||
          (candidate.isInBookshelf && !book.isInBookshelf) ||
          (candidate.isInBookshelf == book.isInBookshelf &&
              candidate.durChapterTime > book.durChapterTime)) {
        book = candidate;
      }
    }
    final found = book;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => found != null
            ? BookDetailPage(book: found)
            : SearchPage(
                initialQuery: BookSourceKind.splitRecordName(bookName).name,
                initialKind: BookSourceKind.splitRecordName(bookName).kind,
              ),
      ),
    );
  }

  /// 失敗、沒有紀錄時的畫面，放在頁首下面（同書籤、標註）。
  Widget _state(BuildContext context, Widget child) => Padding(
    padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final error = _memory._error;
    if (error != null) {
      return _state(
        context,
        AppStateView(
          icon: Icons.error_outline_rounded,
          title: '閱讀統計載入失敗',
          description: userErrorReason(error),
          tone: AppStateTone.error,
          actions: [
            AppStateAction(
              label: _retrying ? '重新載入中…' : '重試',
              icon: Icons.refresh_rounded,
              onPressed: _retrying
                  ? null
                  : () {
                      setState(() => _retrying = true);
                      unawaited(_reload());
                    },
            ),
          ],
        ),
      );
    }

    // 還沒讀好：不知道有沒有紀錄、有幾本，留白；進場中掛上的和讀好的是
    // 同一個清單，讀好了直接換場換上。
    final stats = _memory._stats;
    if (stats == null) {
      if (!_entering) return const SizedBox.shrink();
      return const GroupedListView(
        ready: false,
        loadingLabel: '正在載入閱讀統計',
        children: [],
      );
    }
    final history = stats.history;
    if (history.isEmpty) {
      return GroupedListView(
        empty: _state(
          context,
          const AppStateView(icon: Icons.history_rounded, title: '沒有閱讀紀錄'),
        ),
        children: const [],
      );
    }

    return GroupedListView(
      children: [
        GroupedSection(
          children: [
            GroupedContent(
              child: _StatTiles([
                _StatTile(label: '今天', seconds: stats.today),
                _StatTile(label: '本週', seconds: stats.week),
                _StatTile(label: '總計', seconds: history.total),
              ]),
            ),
          ],
        ),
        if (history.recent.isNotEmpty)
          GroupedSection(
            sliced: true,
            children: [
              if (history.earlier.isNotEmpty)
                const GroupedRow(title: '最近在讀', heading: true),
              for (final entry in history.recent)
                _row(entry.book, subtitle: entry.label),
            ],
          ),
        if (history.earlier.isNotEmpty)
          GroupedSection(
            sliced: true,
            children: [
              for (final group in history.earlier.entries) ...[
                _period(context, group.key, group.value.length),
                ..._expansion.rowsOf(
                  context,
                  group.key,
                  count: group.value.length,
                  row: (i) => Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: AppSpacing.lg,
                    ),
                    child: _row(group.value[i]),
                  ),
                ),
              ],
            ],
          ),
      ],
    );
  }

  Widget _period(BuildContext context, String label, int count) {
    return Semantics(
      expanded: _expansion.isOpen(label),
      child: GroupedRow(
        title: label,
        value: '$count 本',
        trailing: ExpandChevron(turn: _expansion.turnOf(label)),
        onTap: () => _expansion.toggle(context, label),
      ),
    );
  }

  /// 只有畫面附近的書才轉換書名與時長。點開時仍用帶類別的原名。
  Widget _row(BookTime book, {String? subtitle}) => Builder(
    key: ValueKey(book.bookName),
    builder: (context) => GroupedRow(
      translateTitle: false,
      title: context.zh(BookSourceKind.splitRecordName(book.bookName).name),
      titleMark: _kindMark(book.bookName),
      subtitle: subtitle,
      value: _formatDuration(book.readTime),
      onTap: () => _openBook(book.bookName),
    ),
  );

  static String _formatDuration(int totalSeconds) {
    final seconds = totalSeconds < 0 ? 0 : totalSeconds;
    if (seconds < 60) return '$seconds 秒';

    final minutes = seconds ~/ 60;
    if (minutes < 60) return '$minutes 分鐘';

    final hours = minutes ~/ 60;
    final remainingMinutes = minutes % 60;
    if (remainingMinutes == 0) return '$hours 小時';
    return '$hours 小時 $remainingMinutes 分鐘';
  }
}

/// 頂端並排的幾格，等寬。
class _StatTiles extends StatelessWidget implements GroupedSkeletonItem {
  const _StatTiles(this.tiles);

  final List<_StatTile> tiles;

  /// 每一格的數字與標籤照字置中排，整列取最高的一格、各格垂直置中。
  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final tileWidth = width / tiles.length;
    final shapes = [
      for (final tile in tiles) tile.skeletonShape(context, width: tileWidth),
    ];
    final height = shapes.map((shape) => shape.height).reduce(math.max);
    return GroupedItemShape(
      height,
      marks: [
        for (final (index, shape) in shapes.indexed)
          ...shape.marksAt(
            Offset(index * tileWidth, (height - shape.height) / 2),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) =>
      Row(children: [for (final tile in tiles) Expanded(child: tile)]);
}

/// 頂端的一格：大數字配單位，下面一行標籤。一小時內寫分鐘，以上寫小時
/// （一位小數），三格並排放得下。
class _StatTile extends StatelessWidget {
  const _StatTile({required this.label, required this.seconds});

  final String label;
  final int seconds;

  static const double _padding = AppSpacing.sm;
  static const double _labelGap = AppSpacing.xs;

  (String, String) get _valueAndUnit {
    final minutes = (seconds < 0 ? 0 : seconds) ~/ 60;
    if (minutes < 60) return ('$minutes', '分鐘');
    final hours = minutes / 60;
    final text = hours >= 100
        ? hours.round().toString()
        : hours.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
    return (text, '小時');
  }

  /// 數字配單位；[scheme] 為 null 時不帶顏色（骨架只量字）。
  TextSpan _valueSpan(ColorScheme? scheme) {
    final (value, unit) = _valueAndUnit;
    return TextSpan(
      children: [
        TextSpan(
          text: value,
          style: AppTextStyles.titleXl.copyWith(color: scheme?.onSurface),
        ),
        TextSpan(
          text: ' $unit',
          style: AppTextStyles.uiSm.copyWith(color: scheme?.onSurfaceVariant),
        ),
      ],
    );
  }

  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final value = GroupedItemShape.rich(
      context,
      _valueSpan(null),
      width: width,
      maxLines: 1,
    ).centeredIn(width);
    final label = GroupedItemShape.text(
      context,
      this.label,
      style: AppTextStyles.uiSm,
      width: width,
    ).centeredIn(width);
    const valueTop = _padding;
    final labelTop = valueTop + value.height + _labelGap;
    return GroupedItemShape(
      labelTop + label.height + _padding,
      marks: [
        ...value.marksAt(const Offset(0, valueTop)),
        ...label.marksAt(Offset(0, labelTop)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (value, unit) = _valueAndUnit;
    return Semantics(
      container: true,
      label: context.ui('$label $value $unit'),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: _padding),
        child: Column(
          children: [
            DragOverflowText(
              child: UiText.rich(_valueSpan(scheme), maxLines: 1),
            ),
            const SizedBox(height: _labelGap),
            UiText(
              label,
              style: AppTextStyles.uiSm.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
