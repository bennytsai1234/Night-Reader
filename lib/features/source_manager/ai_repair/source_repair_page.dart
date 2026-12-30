import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/ai_repair/ai_repair_session.dart';
import 'package:night_reader/core/ai_repair/ai_repair_step.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/ai_repair/repair_batch_export.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/context_ext.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';
import 'package:share_plus/share_plus.dart';

import 'ai_repair_page.dart';
import 'ai_repair_settings_page.dart';
import 'ai_run_steps.dart';
import 'repair_runs.dart';

/// 修復一批書源：已經有一批在修、修完還沒看過結果，或暫停中的就是這一批時，
/// 推回那一批（ADR 0058）；不然沒設定 AI 服務時先去設定，開始新的一批（暫停中
/// 的別批就結束），AI 用量不設上限。書源管理在一批修完時重讀清單。
Future<void> openSourceRepair(
  BuildContext context,
  List<BookSource> sources, {
  required String title,
  AiRepairSettings? settings,
  RepairRuns? runs,
}) async {
  final navigator = Navigator.of(context);
  final repairs = runs ?? RepairRuns.instance;
  if (repairs.current case final BatchRepairRun current
      when !current.isDone &&
          (!repairs.canStartNew || current.isSameBatch(title, sources))) {
    await navigator.push(current.pageRoute());
    return;
  }
  // 工作結束但結果還沒看過時，不能從另一個入口蓋掉它。
  if (sources.isEmpty || !repairs.canStartNew || !backgroundWorkIdle()) {
    return;
  }
  final aiSettings = settings ?? AiRepairSettings();
  final service = await aiSettings.service();
  final concurrency = await aiSettings.concurrency();
  final preference = await AiTaskPreference.repair.load();
  if (!context.mounted || !repairs.canStartNew || !backgroundWorkIdle()) {
    return;
  }
  if (service == null) {
    await _askForService(context, title);
    return;
  }
  final run = BatchRepairRun(
    SourceRepairBatch(
      sources: sources,
      service: service,
      aiConcurrency: concurrency,
      preference: preference,
    ),
    title: title,
  );
  if (!repairs.adopt(run)) {
    run.disposeWork();
    run.dispose();
    return;
  }
  await navigator.push(run.pageRoute());
}

String _tokens(int count) => count >= 10000
    ? '${(count / 10000).toStringAsFixed(count % 10000 == 0 ? 0 : 1)} 萬 token'
    : '$count token';

/// 整批修復頁：上面是四段進度與 AI 用量，下面照結果分組。返回時修復照跑，
/// 通知欄有進度（ADR 0058）。
class SourceRepairPage extends StatefulWidget {
  const SourceRepairPage({super.key, required this.run, this.autoStart = true});

  final BatchRepairRun run;

  /// 推入動畫播完就開始；截圖與測試傳 false。
  final bool autoStart;

  @override
  State<SourceRepairPage> createState() => _SourceRepairPageState();
}

class _SourceRepairPageState extends State<SourceRepairPage> {
  BatchRepairRun get _run => widget.run;
  SourceRepairBatch get _batch => _run.batch;

  /// 正在打包這批的紀錄：選單那一項先灰掉。
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _run.attach(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      _run.showOn(this, route);
      if (!widget.autoStart) return;
      // 推入動畫播完再開始：校驗開 worker，不和轉場疊在一起（ADR 0018）。
      final animation = route?.animation;
      if (animation == null || animation.isCompleted) {
        _run.start();
        return;
      }
      void begin(AnimationStatus status) {
        if (status != AnimationStatus.completed) return;
        animation.removeStatusListener(begin);
        if (mounted) _run.start();
      }

      animation.addStatusListener(begin);
    });
  }

  @override
  void dispose() {
    _run.detach(this);
    super.dispose();
  }

  void _openSession(AiRepairSession session) => unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AiRepairPage(session: session, owned: false),
      ),
    ),
  );

  /// 暫停中按了繼續：照現在的 AI 服務設定，用同一批書源重開，已經有結果的
  /// 不再處理。
  Future<void> _resume() async {
    if (!_run.canResume) return;
    final service = await AiRepairSettings().service();
    if (!mounted) return;
    if (service == null) {
      await _askForService(context, _run.title);
      return;
    }
    await _run.resume();
  }

  /// 做完，收尾（刪存檔）也好了：才放「完成」。
  bool get _settled => _batch.isFinished && !_run.isUnderway;

  /// 最後一張卡片：做著時「暫停｜結束」，暫停中「繼續｜結束」（使用者
  /// 2026-11-15 在 AI 找書的候選圖上選的甲，修書源照同一套），做完是「完成」。
  List<Widget> _controls() {
    if (_settled) {
      return [
        GroupedRow(
          title: '完成',
          accent: true,
          showChevron: false,
          onTap: () => Navigator.of(context).maybePop(),
        ),
      ];
    }
    return repairRunControls(_run, onResume: _resume);
  }

  @override
  Widget build(BuildContext context) {
    // 暫停後按繼續換成新的一批：先聽這一件，換了再聽新的那一批。
    return ListenableBuilder(
      listenable: _run,
      builder: (context, _) => _build(context),
    );
  }

  Widget _build(BuildContext context) {
    return ListenableBuilder(
      listenable: _batch,
      builder: (context, _) {
        final service = _batch.service;
        return Scaffold(
          extendBodyBehindAppBar: true,
          appBar: GlassNavHeader(
            title: _run.title,
            actions: [
              GlassMenuButton<String>(
                entriesBuilder: (_) => [
                  const GlassMenuItem(
                    value: 'settings',
                    icon: Icons.tune_rounded,
                    label: 'AI 服務設定',
                  ),
                  GlassMenuItem(
                    value: 'export',
                    icon: Icons.ios_share_rounded,
                    label: '分享這批的全部紀錄',
                    enabled: !_exporting && _batch.items.any(_hasResult),
                  ),
                ],
                onSelected: (value) {
                  switch (value) {
                    case 'settings':
                      unawaited(
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const AiRepairSettingsPage(),
                          ),
                        ),
                      );
                    case 'export':
                      unawaited(_export());
                  }
                },
              ),
            ],
          ),
          body: AiRunList(
            stage: _settled,
            fixed: [
              GroupedSection(
                children: [
                  AiRunSteps([
                    for (final stage in repairStages)
                      (
                        state: _stageState(stage),
                        title: repairStageTitle(stage),
                        detail: _stageDetail(stage),
                      ),
                  ]),
                  if (_run.isPaused)
                    GroupedRow(
                      leading: aiInfoIcon(context, Icons.pause_circle_rounded),
                      title: '已暫停',
                      showChevron: false,
                    ),
                  GroupedRow(
                    leading: aiInfoIcon(context, Icons.data_usage_rounded),
                    title: 'AI 用量',
                    value: _tokens(_batch.tokensUsed),
                    showChevron: false,
                  ),
                  GroupedRow(
                    leading: aiInfoIcon(context, Icons.send_rounded),
                    title: '送到',
                    value:
                        '${Uri.tryParse(service.baseUrl)?.host ?? service.baseUrl}'
                        ' · ${service.model}',
                    translateValue: false,
                    showChevron: false,
                  ),
                ],
              ),
              // 整批的結果從第一個修好就陸續列出，維持逐組建立。最後只把
              // 還能操作的「暫停、結束」換成「完成」，已經看過的結果不重播。
              ..._results(context),
            ],
            sections: [GroupedSection(children: _controls())],
          ),
        );
      },
    );
  }

  /// 這一段的副標：做著時是進度（和通知內文同一句），做完是結果。暫停中
  /// 每一段都寫目前的結果。
  String? _stageDetail(RepairStage stage) {
    final current = _batch.stage;
    final paused = _run.isPaused;
    if (!paused && stage.index > current.index) return null;
    if (!paused && stage == current && !_batch.isFinished) {
      return repairStageProgress(_batch);
    }
    int n(RepairOutcome outcome) => _batch.count(outcome);
    return switch (stage) {
      RepairStage.checking => _counts([
        ('沿用校驗結果', _batch.reusedChecks),
        ('沒問題', n(RepairOutcome.healthy)),
        ('不用修', n(RepairOutcome.skipped)),
        ('AI 之前修不好', n(RepairOutcome.aiUnfixable)),
      ]),
      RepairStage.checkingSites => _counts([
        ('網站不在了', n(RepairOutcome.siteGone)),
      ]),
      RepairStage.moving => _counts([('換好', n(RepairOutcome.moved))]),
      RepairStage.repairing => _counts([
        ('AI 修好', n(RepairOutcome.aiFixed)),
        ('套用到同網站', n(RepairOutcome.shared)),
      ]),
      RepairStage.sharing || RepairStage.done => null,
    };
  }

  /// 「沒問題 30 個，不修 2 個」：0 個的不寫，全是 0 時寫「沒有」。
  static String _counts(List<(String, int)> parts) {
    final shown = [
      for (final (label, count) in parts)
        if (count > 0) '$label $count 個',
    ];
    return shown.isEmpty ? '沒有' : shown.join('，');
  }

  /// 出錯或按了結束的那一步畫紅叉（同單一書源的 AI 修），後面的步驟沒做，
  /// 畫成還沒輪到。
  AiRepairStepState _stageState(RepairStage stage) {
    // 暫停中：接著做時從頭一段一段重新走（已經有結果的不再處理）。
    if (_run.isPaused) {
      return AiRepairStepState.waiting;
    }
    final cut = _batch.failedStage ?? _batch.stoppedStage;
    if (cut != null && stage.index >= cut.index) {
      return stage == cut
          ? AiRepairStepState.failed
          : AiRepairStepState.waiting;
    }
    final current = _batch.stage;
    return stage.index < current.index || _batch.isFinished
        ? AiRepairStepState.done
        : stage == current
        ? AiRepairStepState.running
        : AiRepairStepState.waiting;
  }

  /// 一組可能有上百個書源：一列一項（[GroupedSection.sliced]），跨在畫面底邊的
  /// 組才不會整組擠在同一幀建。
  List<Widget> _results(BuildContext context) {
    List<RepairItem> of(Set<RepairOutcome> outcomes) => [
      for (final item in _batch.items)
        if (outcomes.contains(item.outcome)) item,
    ];
    final fixed = of(const {
      RepairOutcome.moved,
      RepairOutcome.aiFixed,
      RepairOutcome.shared,
    });
    final gone = of(const {RepairOutcome.siteGone});
    final goneLeft = _batch.goneLeft;
    final unstable = _batch.unstableItems;
    final unstableLeft = _batch.unstableLeft;
    final notFixed = of(const {RepairOutcome.notFixed})
        .where((item) => !unstable.contains(item))
        .toList();
    final notSaved = of(const {RepairOutcome.notSaved});
    final skipped = of(const {RepairOutcome.skipped});
    final unfixable = of(const {RepairOutcome.aiUnfixable})
        .where((item) => !unstable.contains(item))
        .toList();
    final rest = [
      ('重新校驗就沒問題了', _batch.count(RepairOutcome.healthy)),
      ('沒輪到', _batch.count(RepairOutcome.notTried)),
    ].where((row) => row.$2 > 0).toList();
    final working = [
      for (final item in _batch.items)
        if (item.outcome == null && item.session != null) item,
    ];
    return [
      if (_batch.errorMessage case final error?)
        GroupedSection(
          children: [
            GroupedRow(
              title: '修復中斷',
              subtitle: error,
              maxSubtitleLines: 3,
              showChevron: false,
            ),
          ],
        ),
      if (working.isNotEmpty)
        GroupedSection(
          key: const ValueKey('working'),
          sliced: true,
          children: [
            GroupedRow(
              key: _headingKey,
              title: '正在修 · ${working.length}',
              heading: true,
            ),
            for (final item in working)
              GroupedRow(
                key: _keyOf(item),
                leading: aiRepairStepIcon(context, AiRepairStepState.running),
                translateTitle: false,
                title: item.source.bookSourceName,
                subtitle: _lastStep(item.session!),
                showChevron: true,
                onTap: () => _openSession(item.session!),
              ),
          ],
        ),
      if (fixed.isNotEmpty)
        GroupedSection(
          key: const ValueKey('fixed'),
          sliced: true,
          children: [
            GroupedRow(
              key: _headingKey,
              title: '修好了 · ${fixed.length}',
              heading: true,
            ),
            for (final item in fixed) _itemRow(item),
          ],
        ),
      if (gone.isNotEmpty && goneLeft.isEmpty)
        GroupedSection(
          children: [
            GroupedRow(title: '網站不在了的 ${gone.length} 個已刪除', showChevron: false),
          ],
        )
      else if (goneLeft.isNotEmpty)
        GroupedSection(
          key: const ValueKey('gone'),
          sliced: true,
          children: [
            GroupedRow(
              key: _headingKey,
              title: '網站不在了 · ${goneLeft.length}',
              heading: true,
              subtitle: '已標「網站失效」',
              maxSubtitleLines: 2,
            ),
            for (final item in goneLeft) _itemRow(item),
            if (gone.length > goneLeft.length)
              GroupedRow(
                key: _deletedKey,
                title: '已刪除 ${gone.length - goneLeft.length} 個',
                showChevron: false,
              ),
            GroupedRow(
              key: _deleteKey,
              title: '刪除這 ${goneLeft.length} 個',
              destructive: true,
              showChevron: false,
              onTap: _batch.isEditing
                  ? null
                  : () => unawaited(_delete(goneLeft)),
            ),
          ],
        ),
      if (unstable.isNotEmpty && unstableLeft.isEmpty)
        GroupedSection(
          children: [
            GroupedRow(
              title: '網站不穩定的 ${unstable.length} 個已刪除',
              showChevron: false,
            ),
          ],
        )
      else if (unstableLeft.isNotEmpty)
        GroupedSection(
          key: const ValueKey('unstable'),
          sliced: true,
          children: [
            GroupedRow(
              key: _headingKey,
              title: '網站不穩定 · ${unstableLeft.length}',
              heading: true,
              subtitle: '已判定無法修復，列為可移除',
              maxSubtitleLines: 2,
            ),
            for (final item in unstableLeft) _itemRow(item),
            if (unstable.length > unstableLeft.length)
              GroupedRow(
                key: _deletedKey,
                title: '已刪除 ${unstable.length - unstableLeft.length} 個',
                showChevron: false,
              ),
            GroupedRow(
              key: _deleteKey,
              title: '刪除這 ${unstableLeft.length} 個',
              destructive: true,
              showChevron: false,
              onTap: _batch.isEditing
                  ? null
                  : () => unawaited(_delete(unstableLeft, unstable: true)),
            ),
          ],
        ),
      if (notFixed.isNotEmpty)
        GroupedSection(
          key: const ValueKey('notFixed'),
          sliced: true,
          children: [
            GroupedRow(
              key: _headingKey,
              title: '沒修好 · ${notFixed.length}',
              heading: true,
            ),
            for (final item in notFixed) _itemRow(item),
          ],
        ),
      if (notSaved.isNotEmpty)
        GroupedSection(
          key: const ValueKey('notSaved'),
          sliced: true,
          children: [
            GroupedRow(
              key: _headingKey,
              title: '沒存成功 · ${notSaved.length}',
              heading: true,
            ),
            for (final item in notSaved) _itemRow(item),
          ],
        ),
      if (skipped.isNotEmpty)
        GroupedSection(
          key: const ValueKey('skipped'),
          sliced: true,
          children: [
            GroupedRow(key: _headingKey, title: '不用修', heading: true),
            for (final item in skipped) _nameRow(item),
          ],
        ),
      if (unfixable.isNotEmpty)
        GroupedSection(
          key: const ValueKey('unfixable'),
          sliced: true,
          children: [
            GroupedRow(key: _headingKey, title: 'AI 之前修不好', heading: true),
            for (final item in unfixable) _nameRow(item),
          ],
        ),
      if (rest.isNotEmpty)
        GroupedSection(
          children: [
            for (final (title, count) in rest)
              GroupedRow(title: title, value: '$count 個', showChevron: false),
          ],
        ),
    ];
  }

  /// AI 現在做到哪一步，例如「AI 改了搜尋，試抓中…」。
  static String? _lastStep(AiRepairSession session) =>
      session.job.steps.lastOrNull?.line ?? '準備中…';

  /// 結果陸續插進來時，每一列還是原本那一列。
  static Key _keyOf(RepairItem item) => ValueKey(item.source.bookSourceUrl);

  /// 「刪除這幾個」跟在列後面：按著的時候上面多一列，還是同一顆。
  static const Key _deleteKey = ValueKey(#delete);

  /// 組標題與「已刪除幾個」也一樣：上面多一列時，讀屏停著的還是同一列。
  static const Key _headingKey = ValueKey(#heading);
  static const Key _deletedKey = ValueKey(#deleted);

  /// 只列名稱，點了看原因。
  Widget _nameRow(RepairItem item) => GroupedRow(
    key: _keyOf(item),
    translateTitle: false,
    title: item.source.bookSourceName,
    showChevron: true,
    onTap: () => unawaited(
      showAppAlert<void>(
        context: context,
        title: item.source.bookSourceName,
        translateTitle: false,
        message: item.detail ?? '',
        actions: const [AppAlertAction(label: '關閉', value: null)],
      ),
    ),
  );

  Widget _itemRow(RepairItem item) {
    final session = item.session;
    return GroupedRow(
      key: _keyOf(item),
      translateTitle: false,
      title: item.source.bookSourceName,
      subtitle: item.detail,
      maxSubtitleLines: 2,
      showChevron: session != null,
      onTap: session == null ? null : () => _openSession(session),
    );
  }

  Future<void> _delete(List<RepairItem> items, {bool unstable = false}) async {
    final urls = {for (final item in items) item.source.bookSourceUrl};
    final ok = await showAppConfirm(
      context: context,
      title: '刪除 ${urls.length} 個書源？',
      message: unstable ? '網站不穩定，已判定修不好。' : '網站已經不在了。',
      irreversible: true,
      confirmLabel: '刪除',
    );
    if (!ok || !mounted) return;
    try {
      final count = unstable
          ? await _batch.deleteUnstable(urls)
          : await _batch.deleteGone(urls);
      if (mounted) _say('已刪除 $count 個書源');
    } catch (error, stackTrace) {
      if (mounted) _say(failureMessage('刪除', error, stackTrace));
    }
  }

  static bool _hasResult(RepairItem item) =>
      item.outcome != null || item.session != null;

  Future<void> _export() async {
    setState(() => _exporting = true);
    try {
      final file = await exportRepairBatch(
        _batch,
        title: _run.title,
        into: Directory(
          '${(await AppStoragePaths.temporaryDir()).path}/repair-export',
        ),
      );
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'application/zip')],
          subject: '${_run.title}：全部紀錄',
        ),
      );
    } catch (error, stackTrace) {
      if (mounted) _say(failureMessage('打包紀錄', error, stackTrace));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _say(String message) {
    AppNotice.of(context).show(message);
  }
}

/// 「經過」卡片：AI 修復與 AI 找書做過的每一步。預設收起，只有一列「經過」
/// 與步數；點了展開，照先後一步一列，標題是那一步做的事
/// 還沒有做完的步時不畫。
GroupedSection? aiStepsHistory(
  BuildContext context, {
  required List<AiRepairStep> steps,
  required ExpandableRows<String> expansion,
}) {
  if (steps.isEmpty) return null;
  return GroupedSection(
    children: [
      GroupedRow(
        leading: aiInfoIcon(context, Icons.history_rounded),
        title: '經過',
        value: '${steps.length} 步',
        trailing: ExpandChevron(turn: expansion.turnOf('history')),
        showChevron: false,
        onTap: () => expansion.toggle(context, 'history'),
      ),
      ...expansion.rowsOf(
        context,
        'history',
        count: 1,
        separatorIndent: AiRunSteps.textInset,
        row: (_) => AiRunSteps([
          for (final step in steps)
            step.kind == AiRepairStepKind.restart
                ? (state: step.state, title: '重新開始', detail: step.detail)
                : (state: step.state, title: step.line, detail: null),
        ]),
      ),
    ],
  );
}

/// 還沒設定 AI 服務：問要不要去設定。
Future<void> _askForService(BuildContext context, String title) async {
  final navigator = Navigator.of(context);
  final go = await showAppConfirm(
    context: context,
    title: title,
    message: '還沒設定 AI 服務。',
    confirmLabel: '設定 AI 服務',
  );
  if (!go || !navigator.mounted) return;
  await navigator.push(
    MaterialPageRoute<void>(builder: (_) => const AiRepairSettingsPage()),
  );
}

/// AI 修復與 AI 找書做到一半的最後一張卡片：做著時「暫停｜結束」，暫停中
/// 「繼續｜結束」。
List<Widget> repairRunControls(
  RepairRun run, {
  required Future<void> Function() onResume,
}) {
  final end = repairEndRow(run.phase, run.end);
  if (run.isPaused) {
    return [
      GroupedRow(
        title: '繼續',
        accent: true,
        showChevron: false,
        enabled: run.canResume,
        onTap: run.canResume ? () => unawaited(onResume()) : null,
      ),
      end,
    ];
  }
  final pausing = run.phase == WorkPhase.pausing;
  final busy = pausing || run.phase == WorkPhase.ending;
  return [
    GroupedRow(
      title: pausing ? backgroundWorkPausing : '暫停',
      showChevron: false,
      enabled: !busy,
      onTap: busy ? null : run.pauseNow,
    ),
    end,
  ];
}

/// 「結束」；「正在結束…」不能再按，和停用的動作同一種灰。
Widget repairEndRow(WorkPhase phase, FutureOr<void> Function() onEnd) {
  final ending = phase == WorkPhase.ending;
  return GroupedRow(
    title: ending ? backgroundWorkEnding : '結束',
    destructive: true,
    showChevron: false,
    enabled: !ending,
    onTap: ending ? null : onEnd,
  );
}

/// AI 修復與 AI 找書頁右上角的選單；還沒有紀錄（[hasLog]）時不能複製、分享。
List<GlassMenuItem<String>> aiRunMenuItems({required bool hasLog}) => [
  const GlassMenuItem(
    value: 'settings',
    icon: Icons.tune_rounded,
    label: 'AI 服務設定',
  ),
  GlassMenuItem(
    value: 'copy',
    icon: Icons.copy_rounded,
    label: '複製摘要',
    enabled: hasLog,
  ),
  GlassMenuItem(
    value: 'share',
    icon: Icons.ios_share_rounded,
    label: '分享完整紀錄',
    enabled: hasLog,
  ),
];

/// AI 修復與 AI 找書狀態卡片裡其他列（已暫停、用量、送到、經過）的列首
/// 圖示，和步驟圖示同大小，用分組標題的灰。
Widget aiInfoIcon(BuildContext context, IconData icon) =>
    Icon(icon, size: 22, color: AppChrome.of(context).sectionText);

/// 修復步驟的圖示：做完是綠色勾、做著是轉圈、失敗是紅色叉、還沒開始是空心圓。
Widget aiRepairStepIcon(BuildContext context, AiRepairStepState state) =>
    switch (state) {
      AiRepairStepState.done => Icon(
        Icons.check_circle_rounded,
        size: 22,
        color: context.success,
      ),
      AiRepairStepState.failed => Icon(
        Icons.cancel_rounded,
        size: 22,
        color: context.danger,
      ),
      AiRepairStepState.running => LoadingSpinner(
        size: 22,
        strokeWidth: 2,
        color: Theme.of(context).colorScheme.primary,
      ),
      AiRepairStepState.waiting => Icon(
        Icons.radio_button_unchecked_rounded,
        size: 22,
        color: AppChrome.of(context).sectionText,
      ),
    };
