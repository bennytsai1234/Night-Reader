import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/assistant/assistant_action.dart';
import 'package:night_reader/core/assistant/assistant_history.dart';
import 'package:night_reader/core/assistant/assistant_session.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/features/replace_rule/ai_shelf_ads/ai_shelf_ads_run.dart';
import 'package:night_reader/features/search/ai_find/ai_find_page.dart';
import 'package:night_reader/features/search/ai_find/ai_find_run.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_create_source_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/fade_switch.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:provider/provider.dart';

import 'assistant_catalog.dart';
import 'assistant_conversation.dart';

class AssistantPage extends StatefulWidget {
  const AssistantPage({
    super.key,
    required this.settings,
    this.client,
    this.session,
  });
  final AiRepairSettings settings;
  final AiChatClient? client;
  final AssistantSession? session;

  @override
  State<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends State<AssistantPage>
    with WidgetsBindingObserver {
  final _conversation = AssistantConversationController();
  final _headerKey = GlobalKey();
  final _input = TextEditingController();
  // 輸入框自己監聽文字和焦點，對話更新或送出鈕換狀態時沿用同一個框。
  late final _field = GroupedTextFieldRow(
    key: GlobalKey(),
    controller: _input,
    hintText: '想做什麼',
    keyboardType: TextInputType.multiline,
    minLines: 1,
    maxLines: 5,
  );
  final _undo = UndoNotice();
  AssistantHistory? _history;
  AssistantSession? _session;
  AiService? _service;
  bool _busy = false;
  bool _failed = false;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _input.addListener(_redraw);
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      _service = await widget.settings.service();
      _session = widget.session;
      final history = _session?.history ?? await AssistantHistory.open();
      if (_session == null) await history.load();
      if (!mounted) return;
      _history = history..addListener(_redraw);
    } catch (_) {
      _failed = true;
    }
    _redraw();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _session?.leave();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _history?.removeListener(_redraw);
    _session?.leave();
    _conversation.dispose();
    _input.dispose();
    super.dispose();
  }

  void _redraw() {
    if (!mounted || _waitsForCover) return;
    final cover = pageRouteOf(context)?.secondaryAnimation;
    if (cover != null && cover.isForwardOrCompleted) {
      unawaited(_redrawCovered(cover));
    } else {
      setState(() {});
    }
  }

  /// 工作交給別頁時，新頁正滑進來，底下的對話還會記上結果：等新頁到定位再更新，
  /// 不和它的頭幾格擠在一起。還沒到定位就往回，馬上更新。
  bool _waitsForCover = false;

  Future<void> _redrawCovered(Animation<double> cover) async {
    _waitsForCover = true;
    // 推入的第一格新頁在 offstage 量位置，動畫暫時當成播完。
    await WidgetsBinding.instance.endOfFrame;
    await TransitionSettled.until(cover, (s) => s != AnimationStatus.forward);
    _waitsForCover = false;
    if (mounted) setState(() {});
  }

  void _stop() {
    _session?.cancel();
    _redraw();
  }

  Future<bool> _confirm(AssistantImpact impact) async {
    if (!mounted || pageRouteOf(context)?.isCurrent != true) return false;
    return showAppConfirm(
      context: context,
      title: '${impact.action}？',
      message: impact.message,
      content: impact.items.isEmpty ? null : _ImpactItems(impact.items),
      confirmLabel: impact.action,
      irreversible: impact.irreversible,
    );
  }

  Future<void> _settings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AiRepairSettingsPage(
          settings: widget.settings,
          showAssistant: false,
        ),
      ),
    );
    _service = await widget.settings.service();
    _redraw();
  }

  Future<void> _clear() async {
    if (_busy) return;
    _busy = true;
    // 確認框自己就要建滿一格，被它蓋住的這一頁晚一格再換成不能按的樣子。
    WidgetsBinding.instance.addPostFrameCallback((_) => _redraw());
    try {
      if (!await _confirm(
        const AssistantImpact(
          action: '清除對話',
          message: '已完成的操作不會復原。',
          irreversible: true,
        ),
      )) {
        return;
      }
      final history = _history ??= (await AssistantHistory.open())
        ..addListener(_redraw);
      await history.clear();
      _failed = false;
    } catch (_) {
      if (mounted) AppNotice.of(context).show('清除對話失敗');
    } finally {
      _busy = false;
      _redraw();
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (_busy || text.isEmpty || _history == null) return;
    _conversation.startSend();
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      final service = await widget.settings.service();
      if (!mounted || pageRouteOf(context)?.isCurrent != true) return;
      _service = service;
      if (service == null) {
        await _settings();
        return;
      }
      final shelf = context.read<BookshelfProvider?>();
      final session = _session ??= AssistantSession(
        _history!,
        assistantCatalog(
          app: context.read<SettingsProvider>(),
          theme: context.read<ThemeSettingsProvider>(),
          shelf: shelf!,
          handoffs: AssistantTask.values.toSet(),
        ),
      );
      final count = session.history.turns.length;
      var submitted = false;
      _sending = true;
      final result = await session.send(
        text,
        service: service,
        client: widget.client,
        confirm: _confirm,
        handoff: _handoff,
        changed: () {
          if (!mounted) return;
          // 第一個通知在本次提問存好之後。開始執行和收到結果也會通知。
          if (!submitted && session.history.turns.length > count) {
            submitted = true;
            if (_input.text.trim() == text) _input.clear();
            if (pageRouteOf(context)?.isCurrent == true) {
              _conversation.showLatest(
                still: MediaQuery.disableAnimationsOf(context),
              );
            }
          }
          _redraw();
        },
      );
      if (!mounted) return;
      if (session.history.turns.length == count) {
        AppNotice.of(context).show(result.message);
        return;
      }
      if (result.retry && _input.text.isEmpty) _input.text = text;
      if (result.undo case final undo?) {
        _undo.show(
          context,
          message: (count) => count == 1 ? '已套用' : '已套用 $count 項',
          undo: () async {
            await undo();
            _redraw();
          },
        );
      }
      if (result.book case final book?) {
        shelf?.reloadWhenUncovered();
        await Navigator.of(context).push(
          BookOpenRoute(
            book: book,
            openTarget: ReaderOpenTarget.resume(book),
            readerAction: result.readerAction,
          ),
        );
      }
    } finally {
      _busy = false;
      _sending = false;
      _redraw();
    }
  }

  /// 不取代正在執行、暫停或還沒看過的專門任務。直接開啟原頁面並交給它
  /// 決定如何執行，對話助手不自行啟動背景工作。
  Future<String?> _handoff(AssistantHandoff job) async {
    const busy = '已有工作，請先回到原任務';
    // 原頁允許以新修復取代暫停中的修復。助手沒有取得結束舊工作的同意。
    bool repairBusy() =>
        RepairRuns.instance.current?.isDone == false || !backgroundWorkIdle();
    if (!mounted || pageRouteOf(context)?.isCurrent != true) return '已取消';
    switch (job.task) {
      case AssistantTask.find:
        if (aiFindRuns.current?.isDone == false) return busy;
        unawaited(openAiFind(context, initialDescription: job.description));
      case AssistantTask.create:
        if (repairBusy()) {
          return busy;
        }
        final url = aiCreateUrl(job.url!);
        if (url == null) return '讀不出網站網址';
        unawaited(
          openAiCreateSource(
            context,
            url: url,
            sample: job.sample,
            description: job.description,
          ),
        );
      case AssistantTask.repair:
        final dao = getIt<BookSourceDao>();
        final matches = (await dao.getAllPart()).where(
          (s) => s.bookSourceName == job.source,
        );
        if (matches.isEmpty) return '找不到這個書源';
        if (matches.length > 1) return '有同名的書源，請在書源管理選取';
        if (repairBusy()) {
          return busy;
        }
        if (!await _confirm(
          AssistantImpact(
            action: '開始修復',
            message: '書源「${job.source}」\n${job.description}\n校驗通過會套用修改。',
          ),
        )) {
          return '已取消';
        }
        final source = await dao.getByUrl(matches.single.bookSourceUrl);
        if (!mounted || source == null || source.bookSourceName != job.source) {
          return '書源已變動，沒有修復';
        }
        if (repairBusy()) {
          return busy;
        }
        unawaited(openAiRepair(context, source, description: job.description));
      case AssistantTask.removeAds:
        // 重開 App 可能還沒讀到暫停中的那次。先讓原任務恢復，才知道帶入
        // 描述或回到原工作。開啟本身不會替讀者按「開始找」。
        await restorePausedAiShelfAds();
        if (!mounted || pageRouteOf(context)?.isCurrent != true) return '已取消';
        final resume = aiShelfAdsRuns.current?.isDone == false;
        unawaited(
          openAiShelfAds(
            description: job.description,
            navigator: Navigator.of(context),
          ),
        );
        if (resume) return aiShelfAdsKept;
    }
    return null;
  }

  /// 頁面在 [Material] 外面，繼承到的是最外層提醒漏放 [Material] 用的錯誤字樣
  /// （另一套字型）。先疊上內文字樣，[_layout] 量的一行才和列裡畫的一樣高。
  @override
  Widget build(BuildContext context) => DefaultTextStyle(
    style: Theme.of(context).textTheme.bodyMedium!,
    child: LayoutBuilder(builder: _layout),
  );

  Widget _layout(BuildContext context, BoxConstraints constraints) {
    final turns = _history?.turns ?? const <AssistantTurn>[];
    final service = _service;
    final ready = _history != null;
    final canSend = !_busy && _input.text.trim().isNotEmpty;
    final pending = _session?.busy == true && _sending;
    final settings = service == null && ready
        ? GroupedRow(title: '設定 AI 服務', maxTitleLines: 1, onTap: _settings)
        : null;
    final media = MediaQuery.of(context);
    final inset = ReadableWidth.cardInsetOf(context);
    final width = constraints.maxWidth - inset.horizontal;
    // 多留一個實體像素，讓多行輸入框照游標邊緣捲動，不把游標當超高內容置中。
    final oneLine =
        settings?.skeletonShape(context, width: width).height ??
        const GroupedTextFieldRow(minLines: 1)
                .skeletonShape(context, width: width)
                .height +
            1 / media.devicePixelRatio;
    final headerBottom = AppGlass.headerBottomOf(media.padding.top);
    final toolbarBottom = headerBottom - AppGlass.headerFadeHeight;
    final bottom = media.viewInsets.bottom > 0
        ? media.viewInsets.bottom + AppSpacing.sm
        : media.viewPadding.bottom + AppSpacing.md;
    final available = constraints.maxHeight - bottom;
    // 可以借頁首淡出的留白，不能借按鈕的觸控範圍（含往狀態列下方補的部分）。
    final buttonsEnd = math.max(
      toolbarBottom,
      media.padding.top + AppGlass.buttonSize,
    );
    final inHeader = !_failed && available - oneLine < buttonsEnd;
    final background = AppChrome.of(context).groupedBackground;
    final header = GlassNavHeader(
      key: _headerKey,
      title: inHeader ? null : '對話助手',
      actions: [
        GlassIconButton(
          icon: Icons.delete_outline_rounded,
          tooltip: '清除對話',
          onPressed: _busy || (turns.isEmpty && !_failed) ? null : _clear,
        ),
      ],
    );
    final dock = AssistantDock(
      child:
          settings ??
          AssistantComposer(
            inputHeight: oneLine,
            maxHeight: math.max(oneLine, available - headerBottom),
            field: _field,
            service: service == null ? null : aiFindServiceLabel(service),
            phase: !pending
                ? ComposerPhase.idle
                : _session!.canCancel
                ? ComposerPhase.stoppable
                : ComposerPhase.applying,
            onSend: canSend && ready ? _send : null,
            onStop: _stop,
          ),
    );
    final page = Scaffold(
      extendBodyBehindAppBar: true,
      backgroundColor: background,
      appBar: inHeader ? null : header,
      resizeToAvoidBottomInset: !inHeader,
      // 共用一排時沒有對話區。不能讓後面的清單突然長到全頁高，
      // 否則停在最舊訊息時，會因可捲距離縮短而被往下推。
      body: SizedBox(
        height: inHeader ? 0 : null,
        child: SwapSwitcher(
          value: (_failed, ready),
          child: _failed
              ? const AppStateView(
                  icon: Icons.error_outline_rounded,
                  title: '讀不出對話',
                  tone: AppStateTone.error,
                )
              : ready
              ? AssistantConversation(
                  controller: _conversation,
                  turns: turns,
                  isRunning: _history!.isRunning,
                )
              : const SizedBox.expand(),
        ),
      ),
      bottomNavigationBar: _failed || inHeader
          ? null
          : Padding(
              padding: inset.copyWith(bottom: bottom),
              child: dock,
            ),
    );
    // 只剩一排時，對話和提示都沒有顯示空間。保留它們的狀態，
    // 讓頁首和原輸入框獨佔這一排；換排時送出鈕的舊手勢跟著結束。
    final side =
        ReadableWidth.headerInsetOf(media.size) +
        AppGlass.buttonSize +
        AppSpacing.md;
    final centered = toolbarBottom - (AppGlass.buttonSize + oneLine) / 2;
    final top = math.max(
      media.padding.top,
      math.min(centered, available - oneLine),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        Visibility(
          visible: !inHeader,
          maintainState: true,
          // 輸入框移到上層的同一幀，不先撤掉它的焦點。
          maintainFocusability: true,
          child: page,
        ),
        if (inHeader)
          Material(
            color: background,
            child: Stack(
              children: [
                header,
                Positioned(
                  left: side,
                  right: side,
                  top:
                      (top * media.devicePixelRatio).round() /
                      media.devicePixelRatio,
                  height: oneLine,
                  child: dock,
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// 確認框裡逐項的對象。字級放大時確認框整框一起捲，上千本不能把按鈕擠到
/// 最底下，所以清單自己捲，只排看得到的幾本。
class _ImpactItems extends StatelessWidget {
  const _ImpactItems(this.items);
  final List<String> items;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.3,
    ),
    child: Scrollbar(
      child: ListView.builder(
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        itemCount: items.length,
        itemBuilder: (_, i) => UiText(items[i], translate: false),
      ),
    ),
  );
}
