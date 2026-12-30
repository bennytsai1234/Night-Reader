import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:provider/provider.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/book/book_extensions.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/download/download_failure.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/features/settings/sync_status_text.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/context_ext.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

enum _FailureAction { retry, delete }

// 清單與頁首批次重試共用同一個判斷。已移除的書無法靠重試恢復。
extension _QueueControls on DownloadService {
  _FailureAction? failureAction(DownloadTask task) {
    if (!canRetry(task)) return null;
    return DownloadFailure.isBookRemoved(task.lastErrorReason)
        ? _FailureAction.delete
        : _FailureAction.retry;
  }

  bool canRetryInQueue(DownloadTask task) =>
      failureAction(task) == _FailureAction.retry;

  bool get hasActiveTasks =>
      tasks.any((task) => !task.isCompleted && !task.endedWithFailures);
}

enum _QueueAction { pauseAll, resumeAll, retryFailed, clearCompleted }

typedef _QueueShape = ({
  List<DownloadTask> tasks,
  bool paused,
  bool hasActive,
  bool hasRetryable,
  bool hasCompleted,
});

typedef _QueueSummary = ({
  int waiting,
  int running,
  int paused,
  int failed,
  int latestUpdate,
});

/// 進度的用字照書的類別：小說寫章，漫畫寫話，有聲書寫集。
extension _CountWords on BookSourceKind {
  /// 數量後面的單位，例如「3 / 10 話」。
  String get unit => switch (this) {
    BookSourceKind.comic => '話',
    BookSourceKind.audio => '集',
    _ => '章',
  };
}

/// DownloadManagerPage - 全域背景下載管理頁面
class DownloadManagerPage extends StatefulWidget {
  const DownloadManagerPage({super.key});

  @override
  State<DownloadManagerPage> createState() => _DownloadManagerPageState();
}

class _DownloadManagerPageState extends State<DownloadManagerPage> {
  final UndoNotice _undoNotice = UndoNotice();

  @override
  Widget build(BuildContext context) {
    final service = context.read<DownloadService>();
    return Selector<DownloadService, _QueueShape>(
      selector: (_, service) => (
        tasks: List<DownloadTask>.of(service.tasks),
        paused: service.isPaused,
        hasActive: service.hasActiveTasks,
        hasRetryable: service.tasks.any(service.canRetryInQueue),
        hasCompleted: service.tasks.any(service.canClearCompleted),
      ),
      // 任務會原地更新進度，清單只看身分與順序；進度由對應的列訂閱。
      shouldRebuild: (before, after) =>
          !listEquals(before.tasks, after.tasks) ||
          before.paused != after.paused ||
          before.hasActive != after.hasActive ||
          before.hasRetryable != after.hasRetryable ||
          before.hasCompleted != after.hasCompleted,
      builder: (context, queue, _) => _buildPage(context, service, queue),
    );
  }

  Widget _buildPage(
    BuildContext context,
    DownloadService service,
    _QueueShape queue,
  ) {
    final tasks = queue.tasks;

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassNavHeader(
        title: '背景下載佇列',
        actions: [
          // 頁首右邊只有一顆，動作都收進「更多」；每一項都不能按時整顆停用（ADR 0059）。
          GlassMenuButton<_QueueAction>(
            enabled:
                queue.paused ||
                queue.hasActive ||
                queue.hasRetryable ||
                queue.hasCompleted,
            entriesBuilder: (_) => [
              GlassMenuItem(
                value: service.isPaused
                    ? _QueueAction.resumeAll
                    : _QueueAction.pauseAll,
                label: service.isPaused ? '繼續全部' : '暫停全部',
                icon: service.isPaused
                    ? Icons.play_arrow_rounded
                    : Icons.pause_rounded,
                enabled: queue.paused || queue.hasActive,
              ),
              GlassMenuItem(
                value: _QueueAction.retryFailed,
                label: '重試失敗的',
                icon: Icons.refresh_rounded,
                enabled: queue.hasRetryable,
              ),
              GlassMenuItem(
                value: _QueueAction.clearCompleted,
                label: '清除已完成',
                icon: Icons.delete_sweep_outlined,
                enabled: queue.hasCompleted,
              ),
            ],
            // 選單開著時佇列可能變了：照選的那一項的方向做，從服務當下的
            // 任務挑，不用打開選單時的那一份。
            onSelected: (action) {
              final current = List<DownloadTask>.of(service.tasks);
              switch (action) {
                case _QueueAction.pauseAll:
                  if (!service.isPaused && service.hasActiveTasks) {
                    _togglePause(service);
                  }
                case _QueueAction.resumeAll:
                  if (service.isPaused) _togglePause(service);
                case _QueueAction.retryFailed:
                  for (final task in current.where(service.canRetryInQueue)) {
                    _changeTask(service, task, '重試下載', service.retryTask);
                  }
                case _QueueAction.clearCompleted:
                  _clearCompleted(service);
              }
            },
          ),
        ],
      ),
      body: tasks.isEmpty
          ? Padding(
              padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
              child: const AppStateView(
                icon: Icons.download_done_rounded,
                title: '沒有背景下載任務',
              ),
            )
          : SwipeActionsGroup(
              child: DragReorder(
                ids: [for (final task in tasks) task.bookUrl],
                onReorder: (move) => _reorder(service, move),
                look: const DragReorderLook.slices(
                  separatorIndent: AppGrouped.rowPadding,
                ),
                slidesChanges: true,
                child: GroupedListView(
                  children: [
                    _buildQueueSummary(),
                    GroupedSection(
                      sliced: true,
                      separatorIndent: AppGrouped.rowPadding,
                      children: [
                        for (var index = 0; index < tasks.length; index++)
                          _buildTaskTile(
                            context,
                            service,
                            tasks[index],
                            index,
                            tasks.length,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  /// 拖動一個任務。拖的途中佇列可能多了、少了任務：照服務當下的佇列換算要
  /// 移幾格。
  Future<void> _reorder(DownloadService service, ReorderMove move) => _save(
    '調整下載順序',
    () => service.arrangeTasks(
      (tasks) => move.applyTo(tasks, (task) => task.bookUrl),
    ),
  );

  void _moveTask(DownloadService service, DownloadTask task, int delta) =>
      unawaited(_save('調整下載順序', () => service.moveTask(task.bookUrl, delta)));

  _QueueSummary _queueSummary(DownloadService service) {
    final tasks = service.tasks;
    // 「暫停全部」時進行中與等待中的任務都算暫停。
    final globallyPaused = service.isPaused;
    final waiting = globallyPaused
        ? 0
        : tasks.where((task) => task.isWaiting).length;
    final running = globallyPaused
        ? 0
        : tasks.where((task) => task.isDownloading).length;
    final paused = tasks
        .where(
          (task) =>
              task.isPaused ||
              (globallyPaused && (task.isWaiting || task.isDownloading)),
        )
        .length;
    final failed = tasks.where((task) => task.hasFailures).length;
    final latestUpdate = tasks.fold<int>(
      0,
      (latest, task) =>
          task.lastUpdateTime > latest ? task.lastUpdateTime : latest,
    );

    return (
      waiting: waiting,
      running: running,
      paused: paused,
      failed: failed,
      latestUpdate: latestUpdate,
    );
  }

  Widget _buildQueueSummary() => _Subscribed<_QueueSummary>(
    select: _queueSummary,
    builder: (context, summary) => GroupedSection(
      // 清單的第一組：包在訂閱裡，清單換不到它的上方間距，這裡照清單第一組
      // 給 0（[GroupedListView]）。
      topGap: 0,
      children: [
        GroupedContent(
          child: _SummaryStats([
            ('等待', summary.waiting),
            ('下載中', summary.running),
            ('暫停', summary.paused),
            ('失敗', summary.failed),
          ]),
        ),
        GroupedRow(
          title: '最近任務更新',
          value: _formatTimestamp(summary.latestUpdate),
          translateValue: false,
        ),
      ],
    ),
  );

  Widget _buildTaskTile(
    BuildContext context,
    DownloadService service,
    DownloadTask task,
    int index,
    int taskCount,
  ) => DragReorderItem(
    // 列的狀態跟著書走，換順序時整列一起搬。
    key: ValueKey(task.bookUrl),
    id: task.bookUrl,
    onHold: (rect) =>
        _showTaskMenu(context, rect, service, task, index, taskCount),
    child: _Subscribed<(bool, int, int, int, int, String?, bool)>(
      // 任務是可變物件，取值而不是取物件本身，才能辨認哪一列有變。
      select: (service) => (
        service.isPaused,
        task.totalCount,
        task.successCount,
        task.errorCount,
        task.status,
        task.lastErrorReason,
        // 按了暫停的那一輪收尾完，鈕才換成失敗時的動作。
        service.canRetry(task),
      ),
      builder: (context, _) =>
          _buildTaskContent(context, service, task, index, taskCount),
    ),
  );

  Widget _buildTaskContent(
    BuildContext context,
    DownloadService service,
    DownloadTask task,
    int index,
    int taskCount,
  ) {
    final rawProgress = task.totalCount <= 0
        ? 0.0
        : task.successCount / task.totalCount;
    final progress = rawProgress < 0
        ? 0.0
        : rawProgress > 1
        ? 1.0
        : rawProgress;
    final active = task.isDownloading || task.isWaiting;
    final unit = service.kindOf(task.bookUrl).unit;
    // 「暫停全部」時進行中的任務其實停著，單本的暫停／繼續交給頁首的恢復全部。
    final globallyPaused = service.isPaused && active;
    final reason = DownloadFailure.shownReason(task.lastErrorReason);
    final failure = task.endedWithFailures
        ? '下載失敗'
        : task.errorCount > 0
        ? '${task.errorCount} $unit失敗'
        : null;

    // 仍在下載時保留暫停鈕，等這輪結束才提供重試或刪除。
    final Widget control;
    final action = service.failureAction(task);
    if (action == _FailureAction.delete) {
      control = _TaskControlButton(
        key: const ValueKey('delete'),
        icon: Icons.delete_outline_rounded,
        tooltip: '刪除任務',
        destructive: true,
        onPressed: () => _removeTask(service, task),
      );
    } else if (action == _FailureAction.retry) {
      control = _TaskControlButton(
        icon: Icons.refresh_rounded,
        tooltip: '重試',
        onPressed: () => _changeTask(service, task, '重試下載', service.retryTask),
      );
    } else {
      control = _TaskControlButton(
        icon: task.isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
        tooltip: task.isPaused ? '繼續' : '暫停',
        onPressed: globallyPaused || task.isCompleted
            ? null
            : () => task.isPaused
                  ? _changeTask(service, task, '繼續下載', service.resumeTask)
                  : _changeTask(service, task, '暫停下載', service.pauseTask),
      );
    }

    return SwipeActions(
      key: ValueKey(task.bookUrl),
      trailing: [
        SwipeAction(
          label: '刪除',
          icon: Icons.delete_outline_rounded,
          color: AppTint.rust.color,
          destructive: true,
          onPressed: () => _removeTask(service, task),
        ),
      ],
      child: _TaskRow(
        title: task.bookName,
        progress: progress,
        status: _statusText(task, unit, globallyPaused: globallyPaused),
        statusColor: _statusColor(
          context,
          task,
          globallyPaused: globallyPaused,
        ),
        downloading: task.isDownloading && !globallyPaused,
        failure: failure == null || reason == null || reason.isEmpty
            ? failure
            : '$failure · $reason',
        control: control,
        onMenu: (rect) =>
            _showTaskMenu(context, rect, service, task, index, taskCount),
      ),
    );
  }

  /// [anchor] 是那一列在螢幕上的範圍。
  Future<void> _showTaskMenu(
    BuildContext context,
    Rect anchor,
    DownloadService service,
    DownloadTask task,
    int index,
    int taskCount,
  ) async {
    final value = await showGlassMenu<String>(
      context: context,
      anchor: anchor,
      entries: [
        ...moveMenuItems(index, taskCount),
        GlassMenuItem(
          value: 'details',
          label: '查看失敗原因',
          icon: Icons.info_outline_rounded,
          enabled: task.hasFailures || task.failureSummary() != null,
        ),
        const GlassMenuDivider(),
        const GlassMenuItem(
          value: 'delete',
          label: '刪除任務',
          icon: Icons.delete_outline_rounded,
          destructive: true,
        ),
      ],
    );
    if (value == null || !context.mounted) return;
    _handleTaskMenu(context, service, task, index, value);
  }

  void _handleTaskMenu(
    BuildContext context,
    DownloadService service,
    DownloadTask task,
    int index,
    String value,
  ) {
    switch (value) {
      case 'up':
        _moveTask(service, task, -1);
        break;
      case 'down':
        _moveTask(service, task, 1);
        break;
      case 'details':
        _showFailureDetails(context, task);
        break;
      case 'delete':
        _removeTask(service, task);
        break;
    }
  }

  Future<void> _save(
    String action,
    Future<void> Function() save, {
    Future<void> Function()? retry,
  }) async {
    try {
      await save();
    } catch (error, stack) {
      final message = failureMessage(action, error, stack);
      if (!mounted) return;
      AppNotice.of(context).show(
        message,
        action: (
          label: '重試',
          onPressed: () {
            if (mounted) unawaited(_save(action, retry ?? save));
          },
        ),
      );
    }
  }

  void _togglePause(DownloadService service) {
    unawaited(
      _save('儲存暫停設定', service.togglePause, retry: service.savePausedAll),
    );
  }

  void _changeTask(
    DownloadService service,
    DownloadTask task,
    String action,
    Future<void> Function(String) change,
  ) {
    unawaited(
      _save(action, () async {
        if (service.tasks.contains(task)) await change(task.bookUrl);
      }),
    );
  }

  void _clearCompleted(DownloadService service) {
    unawaited(
      _save('清除完成紀錄', () async {
        final count = await service.clearCompleted();
        if (count > 0 && mounted) {
          AppNotice.of(context).show('已清除 $count 筆完成紀錄，下載內容保留');
        }
      }),
    );
  }

  /// 刪除任務，提示可「復原」（放回原本的位置）。書架上的書沒下載完的章，
  /// 下次開 App 書架自動下載會再排回來（ADR 0008）。
  void _removeTask(DownloadService service, DownloadTask task) {
    unawaited(
      _save('刪除任務', () async {
        // 上次寫入失敗後，讀者可能已換源或重新排了另一段。
        if (!service.tasks.contains(task)) return;
        final removal = await service.removeTask(task.bookUrl);
        if (removal == null || !mounted) return;
        final shelfNote = !task.isCompleted && await _requeuedOnLaunch(task);
        if (!mounted) return;
        _undoNotice.show(
          context,
          message: (count) => count > 1
              ? '已刪除 $count 個任務'
              : shelfNote
              ? '已刪除，重開會再下載，可改暫停'
              : '已刪除任務',
          undo: () => _save('復原下載任務', () => service.restoreTask(removal)),
        );
      }),
    );
  }

  /// 這個沒下載完的任務刪掉後，下次開 App 會不會被書架自動下載排回來。
  Future<bool> _requeuedOnLaunch(DownloadTask task) async {
    try {
      final book = await getIt<BookDao>().getByUrl(task.bookUrl);
      return book != null &&
          book.isInBookshelf &&
          !book.isLocal &&
          book.bookKind != BookSourceKind.audio;
    } catch (error) {
      // 刪除已經存好。查不到書架時仍要能復原。
      AppLog.w('刪除下載任務後讀不到書架: $error');
      return false;
    }
  }

  /// 只寫一句原因：失敗的章與章數不列。沒記到完整原因的舊任務退回短原因。
  void _showFailureDetails(BuildContext context, DownloadTask task) {
    final reason = [
      task.lastErrorMessage?.trim(),
      DownloadFailure.shownReason(task.lastErrorReason)?.trim(),
    ].firstWhere((text) => text != null && text.isNotEmpty, orElse: () => null);
    showAppAlert<void>(
      context: context,
      title: '下載失敗原因',
      message: reason ?? '未記錄詳細原因',
      actions: const [AppAlertAction(label: '關閉', value: null)],
    );
  }

  /// [unit] 是這本書的數量單位（章、話、集）。
  String _statusText(
    DownloadTask task,
    String unit, {
    required bool globallyPaused,
  }) {
    if (task.isCompleted && task.errorCount == 0) {
      return '下載完成';
    }
    if (task.endedWithFailures) {
      return task.totalCount > 0
          ? '${task.successCount} / ${task.totalCount} $unit'
          : '';
    }
    if (globallyPaused) {
      return '已暫停全部 ${task.successCount}/${task.totalCount} $unit';
    }
    if (task.isPaused) {
      return '已暫停 ${task.successCount}/${task.totalCount} $unit';
    }
    if (task.isWaiting) {
      return '等待中 ${task.successCount}/${task.totalCount} $unit';
    }
    return '${task.successCount} / ${task.totalCount} $unit';
  }

  Color _statusColor(
    BuildContext context,
    DownloadTask task, {
    required bool globallyPaused,
  }) {
    // 進度保留一般字色，只有失敗提示用危險色。
    if (task.endedWithFailures) return AppChrome.of(context).sectionText;
    if (task.isPaused || globallyPaused) return context.warning;
    if (task.isCompleted) return context.success;
    return AppChrome.of(context).sectionText;
  }

  String _formatTimestamp(int timestamp) => timestamp <= 0
      ? '尚未更新'
      : shortDateTime(DateTime.fromMillisecondsSinceEpoch(timestamp));
}

/// 只在 [select] 從下載服務取出的值變了才重建的一項（[Selector]）。骨架照
/// 現在的值建出來的那一項算，只讀不訂閱。
class _Subscribed<T> extends StatelessWidget implements GroupedSkeletonItem {
  const _Subscribed({super.key, required this.select, required this.builder});

  final T Function(DownloadService service) select;
  final Widget Function(BuildContext context, T value) builder;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedItemShape.of(
    builder(context, select(context.read<DownloadService>())),
    context: context,
    width: width,
  );

  @override
  Widget build(BuildContext context) => Selector<DownloadService, T>(
    selector: (_, service) => select(service),
    builder: (context, value, _) => builder(context, value),
  );
}

/// 佇列摘要：幾個狀態並排，等寬，數字下面一行標籤。
class _SummaryStats extends StatelessWidget implements GroupedSkeletonItem {
  const _SummaryStats(this.stats);

  final List<(String, int)> stats;

  static const TextStyle _valueStyle = AppTextStyles.titleMd;
  static const TextStyle _labelStyle = AppTextStyles.uiXs;

  /// 每一格的數字與標籤照字置中排，整列取最高的一格、各格垂直置中。
  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final cellWidth = width / stats.length;
    final cells = [
      for (final (label, value) in stats)
        (
          GroupedItemShape.text(
            context,
            '$value',
            style: _valueStyle,
            width: cellWidth,
          ).centeredIn(cellWidth),
          GroupedItemShape.text(
            context,
            label,
            style: _labelStyle,
            width: cellWidth,
          ).centeredIn(cellWidth),
        ),
    ];
    final height = cells
        .map((cell) => cell.$1.height + cell.$2.height)
        .reduce(math.max);
    return GroupedItemShape(
      height,
      marks: [
        for (final (index, (value, label)) in cells.indexed) ...[
          ...value.marksAt(
            Offset(
              index * cellWidth,
              (height - value.height - label.height) / 2,
            ),
          ),
          ...label.marksAt(
            Offset(
              index * cellWidth,
              (height + value.height - label.height) / 2,
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chrome = AppChrome.of(context);
    return Row(
      children: [
        for (final (label, value) in stats)
          Expanded(
            child: Semantics(
              label: context.ui('$label $value'),
              excludeSemantics: true,
              child: Column(
                children: [
                  UiText(
                    '$value',
                    style: _valueStyle.copyWith(color: scheme.onSurface),
                  ),
                  UiText(
                    label,
                    style: _labelStyle.copyWith(color: chrome.sectionText),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// 一個下載任務：書名、進度條、狀態與失敗原因，右側是控制鈕。
class _TaskRow extends StatelessWidget implements GroupedSkeletonItem {
  const _TaskRow({
    required this.title,
    required this.progress,
    required this.status,
    required this.statusColor,
    required this.downloading,
    required this.failure,
    required this.control,
    required this.onMenu,
  });

  final String title;
  final double progress;
  final String status;
  final Color statusColor;

  /// 狀態右側寫「正在下載…」。
  final bool downloading;
  final String? failure;
  final Widget? control;

  /// 點或長按；參數是這一列在螢幕上的範圍。
  final ValueChanged<Rect> onMenu;

  static const EdgeInsets _padding = EdgeInsets.symmetric(
    horizontal: AppGrouped.rowPadding,
    vertical: AppSpacing.md,
  );
  static const double _progressHeight = 4;
  static const String _downloadingText = '正在下載…';
  static final TextStyle _titleStyle = AppTextStyles.bodyBase.copyWith(
    height: 1.3,
    fontWeight: FontWeight.w500,
  );
  static final TextStyle _smallStyle = AppTextStyles.bodySm.copyWith(
    height: 1.3,
  );

  TextSpan _progressAndFailure(BuildContext context) => TextSpan(
    style: _smallStyle.copyWith(color: statusColor),
    children: [
      if (status.isNotEmpty) TextSpan(text: '$status  '),
      TextSpan(
        text: failure,
        style: TextStyle(color: context.danger),
      ),
    ],
  );

  /// 書名、狀態與失敗原因照字排（進度條很細，骨架不畫），控制鈕一塊；
  /// 左邊一欄與控制鈕垂直置中。
  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final inner = width - _padding.horizontal;
    final controlShape = switch (control) {
      final control? => groupedPartShape(control, context),
      null => null,
    };
    final textWidth = switch (controlShape) {
      final shape? => inner - AppSpacing.md - shape.width!,
      null => inner,
    };
    final title = GroupedItemShape.text(
      context,
      this.title,
      style: _titleStyle,
      width: textWidth,
      maxLines: 2,
    );
    final downloading = this.downloading
        ? GroupedItemShape.text(
            context,
            _downloadingText,
            style: _smallStyle,
            width: double.infinity,
          )
        : null;
    final status = failure == null
        ? GroupedItemShape.text(
            context,
            this.status,
            style: _smallStyle,
            width: downloading == null
                ? textWidth
                : textWidth - AppSpacing.md - downloading.width!,
            maxLines: 1,
          )
        : GroupedItemShape.rich(
            context,
            _progressAndFailure(context),
            width: textWidth,
            maxLines: 1,
          );
    final statusTop =
        title.height + AppSpacing.sm + _progressHeight + AppSpacing.sm;
    final statusHeight = math.max(status.height, downloading?.height ?? 0);
    final column = statusTop + statusHeight;
    final row = math.max(column, controlShape?.height ?? 0);
    final columnTop = (row - column) / 2;
    return GroupedItemShape(
      row,
      marks: [
        ...title.marksAt(Offset(0, columnTop)),
        ...status.marksAt(Offset(0, columnTop + statusTop)),
        ...?downloading?.marksAt(
          Offset(textWidth - downloading.width!, columnTop + statusTop),
        ),
        ...?controlShape?.marksAt(
          Offset(inner - controlShape.width!, (row - controlShape.height) / 2),
        ),
      ],
    ).padded(_padding);
  }

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final scheme = Theme.of(context).colorScheme;
    final control = this.control;
    final failure = this.failure;
    return Material(
      color: chrome.groupedSurface,
      child: Builder(
        builder: (rowContext) => PressInk(
          onTap: () => onMenu(globalRectOf(rowContext)),
          onLongPress: () => onMenu(globalRectOf(rowContext)),
          child: Padding(
            padding: _padding,
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DragOverflowText(
                        // 書名，照閱讀偏好的繁簡轉換（ADR 0066）。
                        child: UiText(
                          context.zh(title),
                          translate: false,
                          maxLines: 2,
                          style: _titleStyle.copyWith(color: scheme.onSurface),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      ClipRRect(
                        borderRadius: AppRadius.pillShape,
                        child: LinearProgressIndicator(
                          value: progress,
                          backgroundColor: chrome.separator,
                          minHeight: _progressHeight,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: DragOverflowText(
                              child: failure == null
                                  ? UiText(
                                      status,
                                      maxLines: 1,
                                      style: _smallStyle.copyWith(
                                        color: statusColor,
                                      ),
                                    )
                                  : UiText.rich(
                                      _progressAndFailure(context),
                                      maxLines: 1,
                                    ),
                            ),
                          ),
                          if (downloading) ...[
                            const SizedBox(width: AppSpacing.md),
                            UiText(
                              _downloadingText,
                              style: _smallStyle.copyWith(
                                color: scheme.primary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                if (control != null) ...[
                  const SizedBox(width: AppSpacing.md),
                  control,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 任務列右側的圓形控制鈕（暫停、繼續、重試、刪除任務）。
class _TaskControlButton extends StatelessWidget
    implements GroupedSkeletonItem {
  const _TaskControlButton({
    super.key,
    this.destructive = false,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final bool destructive;

  /// null 時灰掉、點了沒反應。
  final VoidCallback? onPressed;

  static const double _circle = 32;

  /// 點擊範圍裡靠右的圓鈕一塊。
  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    const inset = AppGlass.buttonSize - _circle;
    return GroupedItemShape(
      AppGlass.buttonSize,
      width: AppGlass.buttonSize,
      marks: [
        SkeletonShape(
          const Rect.fromLTWH(inset, inset / 2, _circle, _circle),
          radius: BorderRadius.circular(_circle / 2),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 停用時強調色換回一般字色，整顆再降透明度（[AppDisabled]）。
    final tone = onPressed == null
        ? scheme.onSurface
        : destructive
        ? context.danger
        : scheme.primary;
    final label = context.ui(tooltip);
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        enabled: onPressed != null,
        // excludeSemantics 也排除了子樹手勢的點擊動作，要在這裡補上。
        onTap: onPressed,
        child: PressScale(
          onTap: onPressed,
          // 命中區放大到 44（設計系統的圓形按鈕尺寸），圓鈕 32 靠右貼著
          // 列的內距；點偏一點不會打開整列的選單。
          child: DisabledDim(
            disabled: onPressed == null,
            child: SizedBox.square(
              dimension: AppGlass.buttonSize,
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Container(
                  width: _circle,
                  height: _circle,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: tone.withValues(alpha: 0.12),
                  ),
                  child: Icon(icon, size: 20, color: tone),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
