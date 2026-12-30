import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/core/ai_find/ai_find_avoid.dart';
import 'package:night_reader/core/ai_find/ai_find_prompt.dart';
import 'package:night_reader/core/ai_find/ai_find_session.dart';
import 'package:night_reader/core/ai_repair/ai_repair_step.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_service_wait.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/models/search/ai_find_record.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/explore/widgets/explore_book_item.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:night_reader/shared/widgets/lists/kept_rows.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/features/search/widgets/search_result_item.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_task_preference_row.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_run_steps.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/features/source_manager/ai_repair/source_repair_page.dart'
    show aiInfoIcon, aiRunMenuItems, aiStepsHistory, repairRunControls;
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/fade_switch.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/book/book_kind_mark.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_find_avoid_page.dart';
import 'ai_find_run.dart';
import 'app_ai_find_library.dart';

/// 找書與對話助手共用的多行要求欄。
GroupedSection aiRequestField(
  TextEditingController controller, {
  required String hint,
  int minLines = 4,
}) => GroupedSection(
  children: [
    GroupedTextFieldRow(
      controller: controller,
      hintText: hint,
      keyboardType: TextInputType.multiline,
      minLines: minLines,
      maxLines: 8,
    ),
  ],
);

/// 上次選的深度：只存這台手機、不同步（ADR 0060）。
const String aiFindDepthKey = 'ai_find.depth';

/// 上次輸入的本數：同深度，只存這台手機、不同步。
const String aiFindCountKey = 'ai_find.count';

/// 還沒送出的描述：打一個字存一次，按「開始找書」送出才清掉；只存這台
/// 手機、不同步。
const String aiFindDescriptionKey = 'ai_find.description';

/// 搜尋頁的 ✦：有一次找書在跑、暫停中，或做完還沒看過結果時推回那一頁；
/// 不然推開始前的頁面。[scope] 是搜尋頁
/// 現在的範圍（ADR 0060：照搜尋頁的範圍膠囊）：從「在此書源中搜尋」進來的
/// 只有那一個書源，不存進設定。
Future<void> openAiFind(
  BuildContext context, {
  SearchScope? scope,
  String? initialDescription,
}) async {
  final navigator = Navigator.of(context);
  if (aiFindRuns.current case final AiFindRun current when !current.isDone) {
    await navigator.push(current.pageRoute());
    return;
  }
  await navigator.push(
    MaterialPageRoute<void>(
      builder: (_) =>
          AiFindPage(scope: scope, initialDescription: initialDescription),
    ),
  );
}

/// 開始前那一列「不想看的」右邊的字：只寫幾項，沒有寫「沒有」。
String aiFindAvoidSummary(List<String> avoid) =>
    avoid.isEmpty ? '沒有' : '${avoid.length} 項';

/// 「8.4 萬 token」：頁面上的用量。
String aiFindTokens(int tokens) => tokens < 10000
    ? '$tokens token'
    : '${(tokens / 10000).toStringAsFixed(1)} 萬 token';

/// AI 找書頁：開始前填描述與深度；開始後寫現在在做的事、過程收在「經過」，
/// 做完列推薦與 AI 的說明
/// 給了 [record] 是「過去的找書」的
/// 一次報告。
class AiFindPage extends StatefulWidget {
  AiFindPage({
    super.key,
    this.run,
    this.record,
    AiRepairSettings? settings,
    SharedPreferences? prefs,
    this.startRun,
    this.scope,
    this.initialDescription,
    this.bookPage = _bookDetail,
  }) : settings = settings ?? AiRepairSettings(prefs),
       _prefs = prefs;

  /// 對話助手交來的這一次要求，獨立於讀者還沒送出的找書草稿。
  final String? initialDescription;

  /// 點推薦的一本推哪一頁：書籍詳情（照找到它的書源）。結果頁留在底下，
  /// 返回就回到結果、再點下一本。測試換成假的詳情頁。
  final Widget Function(AggregatedSearchBook book) bookPage;

  static Widget _bookDetail(AggregatedSearchBook book) =>
      BookDetailPage(searchBook: book, cover: (book.book as SearchBook).cover);

  /// 在跑或跑完的那一次；開始前是 null。
  final AiFindRun? run;

  /// 搜尋頁現在的範圍（[openAiFind]）；沒給時照存著的設定。
  final SearchScope? scope;

  /// 過去的一次找書。
  final AiFindRecord? record;

  final AiRepairSettings settings;
  final SharedPreferences? _prefs;

  /// 開始找書時建立那一次；測試換掉它，不連真的書源與 AI 服務。
  final AiFindRun Function({
    required String description,
    required AiFindDepth depth,
    required int count,
    required List<String> avoid,
    required String preference,
    required AiService service,
    required SearchScope scope,
  })?
  startRun;

  @override
  State<AiFindPage> createState() => _AiFindPageState();
}

class _AiFindPageState extends State<AiFindPage> with TickerProviderStateMixin {
  final TextEditingController _description = TextEditingController();
  AiFindRun? _run;
  AiFindDepth _depth = AiFindDepth.normal;
  int _count = aiFindDefaultCount;
  List<String> _avoid = const [];
  SharedPreferences? _loadedPrefs;
  AiService? _service;
  bool _starting = false;

  /// 還沒送出的描述讀回來了：在這之前輸入框裡的字不存，免得把存著的蓋掉。
  bool _draftLoaded = false;

  /// 「經過」與「看過沒推薦」展開了哪個：每次進這一頁都是收起的。
  late final _expansion = ExpandableRows<String>(
    vsync: this,
    changed: () {
      if (mounted) setState(() {});
    },
  );

  /// 書列的內容做完就不變：進度、背景工作的位置換了時不跟著重建。
  final KeptRows _pickRows = KeptRows();

  /// 進行中與暫停中的卡片：每問一輪、按暫停時，字沒變的列不跟著重建。
  final KeptRows _rows = KeptRows();

  /// 進場播完了。
  bool _entered = false;

  /// 進場播完之後才在這一頁看著做完的那一次：結果淡入的頭幾格還全透明。
  AiFindSession? _finishedHere;

  /// 結果一次冒出好幾本：做完時淡入，按「看過沒推薦」時從上往下拉開。
  /// 換成結果的下一格才第一次畫外框，第一本再晚一格（-1）：不和它擠同一格。
  final RowBatch _arriving = RowBatch(first: -1, perFrame: 1);
  final RowBatch _expanding = RowBatch(first: 5, perFrame: 2);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_entering != null) return;
    _entering = TransitionSettled.entered(context).then((_) => _entered = true);
  }

  Future<void>? _entering;

  @override
  void initState() {
    super.initState();
    _run = widget.run;
    _description
      ..addListener(_redraw)
      ..addListener(_saveDescription);
    BackgroundWork.instance.addListener(_workChanged);
    final run = _run;
    if (run != null) {
      _attach(run);
    } else if (widget.record == null) {
      unawaited(_loadDraft());
    }
  }

  Future<SharedPreferences> _prefs() async =>
      widget._prefs ?? await SharedPreferences.getInstance();

  Future<void> _loadDraft() async {
    final prefs = await _prefs();
    final service = await widget.settings.findService();
    if (!mounted) return;
    // 讀的時候使用者已經打了字就留著他打的。
    if (_description.text.isEmpty) {
      _description.text =
          widget.initialDescription ??
          prefs.getString(aiFindDescriptionKey) ??
          '';
    }
    _draftLoaded = true;
    setState(() {
      _depth = AiFindDepth.fromName(prefs.getString(aiFindDepthKey));
      _count = (prefs.getInt(aiFindCountKey) ?? aiFindDefaultCount).clamp(
        1,
        aiFindMaxCount,
      );
      _avoid = AiFindAvoid.read(prefs);
      _loadedPrefs = prefs;
      _service = service;
    });
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  /// 這一頁正顯示著的報告。
  AiFindRecord? _shownRecord;

  /// 上一次建好的整頁，與等著下一格換上的報告（[_holdReport]）。
  Widget? _page;
  AiFindRecord? _nextReport;

  /// 剛找完、還在這一頁看著：這一格前面接著交件的收尾，再整頁換成結果會太久。
  /// 這一格照原樣畫，下一格才換上。
  bool _holdReport(AiFindRecord? record) {
    if (record == null ||
        widget.record != null ||
        _page == null ||
        identical(record, _shownRecord) ||
        identical(record, _nextReport)) {
      return false;
    }
    _nextReport = record;
    WidgetsBinding.instance.addPostFrameCallback((_) => _redraw());
    return true;
  }

  /// 報告做完就不再變。背景工作收尾、位置空出來時只有「補充條件」跟著換
  /// （[_FollowUpRow]），整頁不在結果淡入的第二格又重建一次。
  void _workChanged() {
    final record = _run?.session.record;
    if (record == null || !identical(record, _shownRecord)) _redraw();
  }

  /// 描述打一個字存一次：退出再進來還在；清空就是沒有。
  void _saveDescription() {
    if (!_draftLoaded || widget.initialDescription != null) return;
    final text = _description.text;
    unawaited(() async {
      final prefs = await _prefs();
      if (text.isEmpty) {
        await prefs.remove(aiFindDescriptionKey);
      } else {
        await prefs.setString(aiFindDescriptionKey, text);
      }
    }());
  }

  /// 頁面看著這一次：通知點了不再推一頁；推入動畫播完才開始（ADR 0018）。
  /// 每一輪的進度、暫停與結束都由這一次通知。
  void _attach(AiFindRun run) {
    run
      ..attach(this)
      ..addListener(_workChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = pageRouteOf(context);
      run.showOn(this, route);
      final animation = route?.animation;
      if (animation == null || animation.isCompleted) {
        run.start();
        return;
      }
      void begin(AnimationStatus status) {
        if (status != AnimationStatus.completed) return;
        animation.removeStatusListener(begin);
        if (mounted) run.start();
      }

      animation.addStatusListener(begin);
    });
  }

  @override
  void dispose() {
    _description.dispose();
    _expansion.dispose();
    BackgroundWork.instance.removeListener(_workChanged);
    final run = _run;
    if (run != null) {
      run
        ..removeListener(_workChanged)
        ..detach(this);
    }
    super.dispose();
  }

  void _say(String message) {
    AppNotice.of(context).show(message);
  }

  /// 背景工作的位置空著、也沒有還沒看過結果的那一次（ADR 0058）。
  bool get _slotFree => backgroundWorkIdle() && aiFindRuns.canStartNew;

  bool get _canStart =>
      !_starting && _description.text.trim().isNotEmpty && _slotFree;

  Future<void> _start() async {
    if (!_canStart) return;
    FocusScope.of(context).unfocus();
    setState(() => _starting = true);
    try {
      final service = await widget.settings.findService();
      if (!mounted) return;
      if (service == null) {
        await _askForService();
        return;
      }
      // 讀設定的時候別的工作可能開始了。
      if (!_slotFree) return;
      final prefs = await _prefs();
      await prefs.setInt(aiFindCountKey, _count);
      final scope = widget.scope ?? SearchScope.fromPrefs(prefs);
      final description = _description.text.trim();
      final run = (widget.startRun ?? _defaultRun)(
        description: description,
        depth: _depth,
        count: _count,
        avoid: AiFindAvoid.read(prefs),
        preference: AiTaskPreference.find.read(prefs),
        service: service,
        scope: scope,
      );
      if (!mounted || !aiFindRuns.adopt(run)) {
        run
          ..disposeWork()
          ..dispose();
        return;
      }
      // 描述交給這一次了，下次進來從空白開始。
      _draftLoaded = false;
      if (widget.initialDescription == null) {
        await prefs.remove(aiFindDescriptionKey);
      }
      if (!mounted) return;
      setState(() => _run = run);
      _attach(run);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  /// 沒設定 AI 服務：提示框帶去設定頁（開始與繼續都一樣）。
  Future<void> _askForService() async {
    final configure = await showAppConfirm(
      context: context,
      title: 'AI 找書',
      message: '還沒設定 AI 服務。',
      confirmLabel: '設定 AI 服務',
    );
    if (configure && mounted) await _openSettings();
  }

  /// 選了深度就存：退出再進來停在這一個。
  void _pickDepth(AiFindDepth depth) {
    setState(() => _depth = depth);
    unawaited(
      _prefs().then((prefs) => prefs.setString(aiFindDepthKey, depth.name)),
    );
  }

  /// 暫停中按了繼續：照現在的 AI 服務設定，從存的那一輪接著問。
  Future<void> _resume(AiFindRun run) async {
    if (!run.canResume) return;
    final service = await widget.settings.findService();
    if (!mounted) return;
    if (service == null) {
      await _askForService();
      return;
    }
    await run.resume(confirmChange: _confirmServiceChange);
  }

  Future<bool> _confirmServiceChange(String label) async {
    if (!mounted) return false;
    return showAppConfirm(
      context: context,
      title: '確認接續的 AI 服務',
      message: '目前的服務或模型有變，或無法核對先前的設定。繼續會把先前的對話、查過的書和讀過的片段送到 $label。',
      confirmLabel: '繼續',
    );
  }

  Future<void> _followUp(AiFindRun run) async {
    if (_starting || !run.isFinished) return;
    setState(() => _starting = true);
    try {
      final text = await showAppPrompt(
        context: context,
        title: '補充條件',
        hintText: '例如：保留第二本，其他改找已完結的',
        maxLines: 4,
        submitLabel: '接著找',
      );
      if (!mounted || text == null || text.isEmpty) return;
      final service = await widget.settings.findService();
      if (!mounted) return;
      if (service == null) {
        await _askForService();
        return;
      }
      final began = await run.followUp(
        text,
        confirmChange: _confirmServiceChange,
      );
      if (!mounted) return;
      if (began) {
        _expansion.retainWhere((_) => false);
      } else if (!backgroundWorkIdle()) {
        _say('有其他工作進行中，請稍後再試');
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  static AiFindRun _defaultRun({
    required String description,
    required AiFindDepth depth,
    required int count,
    required List<String> avoid,
    required String preference,
    required AiService service,
    required SearchScope scope,
  }) => AiFindRun(
    AiFindSession(
      description: description,
      depth: depth,
      count: count,
      avoid: avoid,
      library: AppAiFindLibrary(scope: scope),
      preference: preference,
      service: service,
      serviceLabel: aiFindServiceLabel(service),
      scope: scope.toString(),
    ),
  );

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const AiRepairSettingsPage()),
    );
    if (!mounted || _run != null) return;
    final service = await widget.settings.findService();
    if (mounted) setState(() => _service = service);
  }

  /// 本數：輸入 1 到 [aiFindMaxCount] 的整數，其他的不收、提示框留著。
  Future<void> _pickCount() async {
    final typed = await showAppPrompt(
      context: context,
      title: '要找幾本',
      initialText: '$_count',
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      errorOf: (text) {
        final count = int.tryParse(text);
        return count == null || count < 1 || count > aiFindMaxCount
            ? '請輸入 1 到 $aiFindMaxCount'
            : null;
      },
    );
    if (typed != null && mounted) setState(() => _count = int.parse(typed));
  }

  /// 「不想看的」清單頁；回來時照改過的清單更新那一列。
  Future<void> _openAvoid() async {
    final prefs = await _prefs();
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => AiFindAvoidPage(prefs: prefs)),
    );
    if (mounted) setState(() => _avoid = AiFindAvoid.read(prefs));
  }

  Future<void> _copySummary(AiFindSession session) async {
    await Clipboard.setData(ClipboardData(text: session.log.summary));
    if (mounted) _say('已複製摘要');
  }

  Future<void> _shareFullLog(AiFindSession session) async {
    final file = await session.log.file();
    if (file == null) {
      if (mounted) _say('完整紀錄沒有存成檔案');
      return;
    }
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'text/plain')],
        subject: 'AI 找書紀錄：${session.description}',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = _run?.session;
    final record = widget.record ?? session?.record;
    if (_holdReport(record)) return _page!;
    _nextReport = null;
    _shownRecord = record;
    if (_entered && session != null && record == null) {
      _finishedHere = session;
    } else if (_finishedHere != null) {
      if (identical(_finishedHere, session)) _arrive();
      _finishedHere = null;
    }
    return _page = Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassNavHeader(
        title: 'AI 找書',
        actions: [
          if (widget.record == null)
            GlassMenuButton<String>(
              entriesBuilder: (_) => aiRunMenuItems(hasLog: session != null),
              onSelected: (value) {
                switch (value) {
                  case 'settings':
                    unawaited(_openSettings());
                  case 'copy' when session != null:
                    unawaited(_copySummary(session));
                  case 'share' when session != null:
                    unawaited(_shareFullLog(session));
                }
              },
            ),
        ],
      ),
      body: NotificationListener<ScrollUpdateNotification>(
        onNotification: _onScroll,
        child: SwapSwitcher(
          value: record == null && session == null,
          inCurve: AppMotion.stageSwapInCurve,
          outCurve: AppMotion.stageSwapOutCurve,
          child: widget.record != null
              // 看過去的紀錄不會換場，照一般的清單排。
              ? GroupedListView(
                  children: [
                    _reportHead(widget.record!),
                    ..._report(context, widget.record!, finished: false),
                  ],
                )
              : record != null
              ? AiRunList(
                  stage: true,
                  fixed: [_reportHead(record)],
                  sections: _report(context, record, finished: true),
                )
              : session != null
              ? AiRunList(
                  stage: false,
                  fixed: [
                    _rows.of(
                      'head',
                      (session.description, session.depth),
                      () => _head(
                        session.description,
                        '深度：${session.depth.label}',
                      ),
                    ),
                  ],
                  sections: _running(context, _run!, session),
                )
              : GroupedListView(children: _draft(context)),
        ),
      ),
    );
  }

  /// 這次送到哪個服務、哪個模型（卡片裡「送到」那一列的值）。
  String? get _sentTo {
    final label = _run?.session.serviceLabel;
    if (label != null && label.isNotEmpty) return label;
    final service = _service;
    return service == null ? null : aiFindServiceLabel(service);
  }

  /// 卡片裡的一列「送到」；還沒設好服務時不出現。
  /// 「送到」這一列；同一張卡片的其他列有圖示時（進行中）帶 [leading]。
  Widget? _sentToRow({Widget? leading}) => switch (_sentTo) {
    final label? => GroupedRow(
      leading: leading,
      title: '送到',
      value: label,
      translateValue: false,
      showChevron: false,
    ),
    null => null,
  };

  List<Widget> _draft(BuildContext context) => [
    aiRequestField(_description, hint: '想看什麼樣的書'),
    GroupedSection(
      children: [
        GroupedContent(
          padding: GroupedContent.segmentedPadding,
          child: GlassSegmented<AiFindDepth>(
            segments: [
              for (final depth in AiFindDepth.values)
                GlassSegment(depth, depth.label),
            ],
            selected: _depth,
            onChanged: _pickDepth,
          ),
        ),
        GroupedHelpRow(
          title: '深度的差別',
          sections: [
            for (final depth in AiFindDepth.values)
              (heading: depth.label, items: depth.points),
          ],
        ),
      ],
    ),
    GroupedSection(
      children: [
        GroupedRow(
          title: '本數',
          value: '$_count 本',
          onTap: () => unawaited(_pickCount()),
        ),
        AiTaskPreferenceRow(AiTaskPreference.find, prefs: _loadedPrefs),
        GroupedRow(
          title: '不想看的',
          value: aiFindAvoidSummary(_avoid),
          onTap: () => unawaited(_openAvoid()),
        ),
      ],
    ),
    GroupedSection(
      children: [
        ?_sentToRow(),
        GroupedRow(
          title: '開始找書',
          accent: true,
          showChevron: false,
          enabled: _canStart,
          onTap: _canStart ? () => unawaited(_start()) : null,
        ),
      ],
    ),
  ];

  /// 最上面那張卡片：使用者自己寫的描述照原文（ADR 0066），做完時原地換副標。
  static GroupedSection _head(String description, String about) =>
      GroupedSection(
        children: [
          GroupedRow(
            translateTitle: false,
            title: description,
            subtitle: about,
            showChevron: false,
            maxTitleLines: 3,
          ),
        ],
      );

  static GroupedSection _reportHead(AiFindRecord record) => _head(
    record.description,
    '深度：${AiFindDepth.fromName(record.depth).label} · '
    '${aiFindTokens(record.tokens)}',
  );

  /// 進行中與暫停中：描述下面一張是現在在做的事（暫停中是「已暫停」）與
  /// 用量，問過的輪收在「經過」；最後一張卡片兩列，做著時「暫停｜結束」，
  /// 暫停中「繼續｜結束」。
  List<Widget> _running(
    BuildContext context,
    AiFindRun run,
    AiFindSession session,
  ) {
    final rounds = session.rounds;
    // 暫停中做到一半的那一輪不留，問過的都算經過。
    final past = run.isPaused || rounds.isEmpty
        ? rounds
        : rounds.sublist(0, rounds.length - 1);
    final failed =
        !run.isPaused && rounds.lastOrNull?.state == AiRepairStepState.failed;
    final history = aiStepsHistory(context, steps: past, expansion: _expansion);
    final iconColor = AppChrome.of(context).sectionText;
    return [
      GroupedSection(
        children: [
          if (run.isPaused)
            GroupedRow(
              leading: aiInfoIcon(context, Icons.pause_circle_rounded),
              title: '已暫停',
              subtitle: session.interrupted
                  ? aiInterruptedText(session.retryAt)
                  : null,
              maxSubtitleLines: 3,
              showChevron: false,
            )
          else
            AiRunSteps([
              (
                state: failed
                    ? AiRepairStepState.failed
                    : AiRepairStepState.running,
                title: session.now,
                detail: null,
              ),
            ]),
          _rows.of(
            'tokens',
            (session.tokens, iconColor),
            () => GroupedRow(
              leading: aiInfoIcon(context, Icons.data_usage_rounded),
              title: 'AI 用量',
              value: aiFindTokens(session.tokens),
              showChevron: false,
            ),
          ),
          if (_sentTo case final label?)
            _rows.of(
              'sentTo',
              (label, iconColor),
              () =>
                  _sentToRow(leading: aiInfoIcon(context, Icons.send_rounded))!,
            ),
        ],
      ),
      AiRunList.history(context, history),
      GroupedSection(
        children: repairRunControls(run, onResume: () => _resume(run)),
      ),
    ];
  }

  /// 做完的結果淡入：頭幾格還全透明，一格建一本。看得到之後到都建好之前，在
  /// 畫面上的當下建完：手機忙、馬上往下捲，或前面的書比估的矮、後面的往上移。
  void _arrive() {
    final scheduler = SchedulerBinding.instance;
    final start = scheduler.currentFrameTimeStamp;
    _arrivalSeen = false;
    var arrived = false;
    unawaited(
      _arriving.begin().then((frames) async {
        for (var i = 0; i < frames && mounted; i++) {
          await scheduler.endOfFrame;
        }
        arrived = true;
      }),
    );
    void tick(Duration now) {
      if (!mounted) return;
      final at = (now - start).inMicroseconds / AppMotion.fade.inMicroseconds;
      if (arrived ||
          AppMotion.stageSwapInCurve.transform(math.min(at, 1)) > 0) {
        _arrivalSeen = true;
        _showArrived();
      }
      if (!arrived) scheduler.scheduleFrameCallback(tick);
    }

    scheduler.scheduleFrameCallback(tick);
  }

  /// 結果淡入到看得到了。
  bool _arrivalSeen = true;

  void _showArrived() {
    if (!_arrivalSeen) return;
    _arriving.showExposed(top: _topOnScreen, shown: _screenBottom);
  }

  /// 這一格捲了多遠：捲動已經算好、列還沒重排，位置停在上一格。
  double _scrolled = 0;

  double _topOnScreen(RenderBox row) =>
      row.localToGlobal(Offset.zero).dy - _scrolled;

  double get _screenBottom => MediaQuery.sizeOf(context).height;

  /// 還沒建完就捲清單：捲進來的書這一格就看得到。
  bool _onScroll(ScrollUpdateNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    if (_scrolled == 0) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _scrolled = 0);
    }
    _scrolled += notification.scrollDelta ?? 0;
    _showArrived();
    _showPassed();
    return false;
  }

  /// 拉開「看過沒推薦」的動畫；停著時不是這一個。
  Animation<double>? _passedReveal;

  void _togglePassed() {
    _expanding.begin();
    _expansion.toggle(context, 'passed');
    final reveal = _expansion.turnOf('passed');
    if (identical(reveal, _passedReveal)) return;
    _passedReveal = reveal..addListener(_showPassed);
  }

  /// 列停在原位、下緣往下拉開：手機忙、一格拉開一大段時，那一段裡在畫面上的
  /// 書當下建完。
  void _showPassed() {
    final reveal = _passedReveal;
    if (reveal == null) return;
    _expanding.showExposed(
      top: (row) {
        if (_topOnScreen(row) >= _screenBottom) return double.infinity;
        final rows = row.parent! as RenderBox;
        return row.localToGlobal(Offset.zero, ancestor: rows).dy /
            rows.size.height;
      },
      // 拉到底了：畫面上的都看得到。
      shown: reveal.isCompleted ? double.infinity : reveal.value,
    );
  }

  Widget _pickRow(
    AiFindPick pick, {
    required Object id,
    required RowBatch batch,
  }) {
    final row = _AiFindPickRow(
      pick: pick,
      bookPage: widget.bookPage,
      ownLayer: identical(batch, _arriving),
    );
    return _pickRows.of(
      id,
      (pick, widget.bookPage),
      () =>
          LaterRow(batch: batch, height: row.roughHeight(context), child: row),
    );
  }

  /// 做完的那一次（[finished]，最後一張是「完成」）或過去的一次。
  List<Widget> _report(
    BuildContext context,
    AiFindRecord record, {
    required bool finished,
  }) {
    final bodyStyle = AppTextStyles.bodySm.copyWith(
      color: Theme.of(context).colorScheme.onSurface,
    );
    return [
      if (record.outcome != AiFindOutcome.found)
        GroupedSection(
          children: [
            const GroupedRow(title: '沒有找完', heading: true),
            GroupedRow(
              title: record.outcome == AiFindOutcome.stopped
                  ? '已結束'
                  : record.failure.isEmpty
                  ? '沒有找完'
                  : record.failure,
              showChevron: false,
              maxTitleLines: 6,
            ),
          ],
        )
      else ...[
        if (record.picks.isNotEmpty)
          GroupedSection(
            children: [
              GroupedRow(title: '推薦 · ${record.picks.length}', heading: true),
              for (final (i, pick) in record.picks.indexed)
                _pickRow(pick, id: ('pick', i), batch: _arriving),
            ],
          ),
        if (record.passed.isNotEmpty)
          GroupedSection(
            children: [
              GroupedRow(
                title: '看過沒推薦',
                value: '${record.passed.length} 本',
                trailing: ExpandChevron(turn: _expansion.turnOf('passed')),
                showChevron: false,
                onTap: _togglePassed,
              ),
              ..._expansion.rowsOf(
                context,
                'passed',
                count: record.passed.length,
                row: (i) => _pickRow(
                  record.passed[i],
                  id: ('passed', i),
                  batch: _expanding,
                ),
              ),
            ],
          ),
        if (record.summary.trim().isNotEmpty)
          GroupedSection(
            children: [
              LaterRow(
                batch: _arriving,
                height: _roughTextHeight(
                  context,
                  record.summary,
                  bodyStyle,
                  width:
                      MediaQuery.sizeOf(context).width -
                      ReadableWidth.insetOf(context).horizontal -
                      AppGrouped.margin * 2 -
                      AppGrouped.rowPadding * 2,
                ),
                child: GroupedContent(
                  child: UiText(
                    context.zh(record.summary),
                    translate: false,
                    style: bodyStyle,
                  ),
                ),
              ),
            ],
          ),
      ],
      if (finished)
        GroupedSection(
          children: [
            if (_run case final run?) ...[
              if (run.session.canFollowUp)
                _SettledRow(
                  run: run,
                  row: () => GroupedRow(
                    title: '補充條件',
                    enabled:
                        !_starting && run.isFinished && backgroundWorkIdle(),
                    onTap: () => unawaited(_followUp(run)),
                  ),
                ),
              _SettledRow(
                run: run,
                row: () => GroupedRow(
                  title: '完成',
                  accent: true,
                  showChevron: false,
                  enabled: run.isFinished,
                  onTap: () => Navigator.of(context).maybePop(),
                ),
              ),
            ],
          ],
        ),
    ];
  }
}

/// 一段字大約多高：量一個漢字實際多寬、一行多高（量過的記著），其餘照字數估，
/// 不排整段。估高了，建好後變矮，下面還沒建的列會往上露出來，所以寧可估矮：
/// 介面字型的漢字可能不到一個字寬，英文字母、數字與空格（[_narrowEm]）又窄得多。
double _roughTextHeight(
  BuildContext context,
  String text,
  TextStyle style, {
  required double width,
}) {
  final Size(width: wide, height: line) = GroupedItemShape.textSize(
    context,
    '漢',
    // 這裡還在頁面外面：畫出來時套的字型在這個字樣裡。
    style: Theme.of(context).textTheme.bodyMedium!.merge(style),
    maxWidth: double.infinity,
  );
  final narrow =
      MediaQuery.textScalerOf(context).scale(style.fontSize!) * _narrowEm;
  var length = 0.0;
  // 照看到的一個字算：一個表情符號由好幾個碼組成，逐碼算會多好幾個字寬。
  for (final char in text.characters) {
    length += char.codeUnitAt(0) < 0x2E80 ? narrow : wide;
  }
  return (length / width).ceil() * line;
}

/// 漢字以外的字最少當幾個字寬。
const double _narrowEm = 0.4;

/// 結果底下的動作：收尾（存成過去的找書）完才能按，自己跟著換。
class _SettledRow extends StatelessWidget
    implements GroupedRowLike, GroupedSkeletonItem {
  const _SettledRow({required this.run, required this.row});

  final AiFindRun run;
  final GroupedRow Function() row;

  @override
  bool get hasLeading => false;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => row().skeletonShape(context, width: width);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([run, BackgroundWork.instance]),
    builder: (_, _) => row(),
  );
}

/// 推薦或排除的一本：封面、書名、「作者 · 字數 · 分類」與理由（不截斷）；
/// 點了照找到它的書源進書籍詳情。從「過去的找書」推入時，骨架照同樣的三段
/// 字與封面算（[skeletonShape]，ADR 0029）。
class _AiFindPickRow extends StatelessWidget implements GroupedSkeletonItem {
  const _AiFindPickRow({
    required this.pick,
    required this.bookPage,
    required this.ownLayer,
  });

  final AiFindPick pick;
  final Widget Function(AggregatedSearchBook book) bookPage;

  /// 自己一層：一格多一本時，前面畫好的不跟著重畫。
  final bool ownLayer;

  static const EdgeInsets _padding = EdgeInsets.fromLTRB(
    AppGrouped.margin,
    AppSpacing.md,
    AppGrouped.margin,
    AppSpacing.md,
  );

  /// 封面右邊那一欄的三段字：每段上面空多少、字與字樣。[zh] 換成介面的
  /// 繁簡，預設是 `context.zh`。
  List<(double, String, TextStyle)> _lines(
    BuildContext context, {
    String Function(String text)? zh,
  }) {
    zh ??= context.zh;
    final book = pick.book;
    final scheme = Theme.of(context).colorScheme;
    return [
      (
        0,
        zh(book.name),
        AppTextStyles.bodyBase.copyWith(
          height: 1.3,
          color: scheme.onSurface,
          fontWeight: FontWeight.w600,
        ),
      ),
      (
        2,
        formatSearchResultMetadata(
          author: zh(book.author ?? ''),
          kind: zh(book.kind ?? ''),
          wordCount: book.wordCount,
          ui: context.ui,
        ),
        AppTextStyles.bodySm.copyWith(
          height: 1.35,
          color: scheme.onSurfaceVariant,
        ),
      ),
      (
        AppSpacing.xs,
        zh(pick.reason),
        AppTextStyles.bodySm.copyWith(height: 1.45, color: scheme.onSurface),
      ),
    ];
  }

  /// 這一列大約多高：理由照字數估，不排字。還沒建時佔位用（[LaterRow]）。
  ///
  /// 找完的那一格會一次估完所有推薦的書：繁簡換了字數也差不多，不先換。
  double roughHeight(BuildContext context) {
    final width =
        MediaQuery.sizeOf(context).width -
        ReadableWidth.insetOf(context).horizontal -
        AppGrouped.margin * 2 -
        _padding.horizontal -
        ExploreBookItem.coverWidth -
        AppSpacing.lg;
    var height = 0.0;
    for (final (gap, text, style) in _lines(context, zh: (text) => text)) {
      height += gap + _roughTextHeight(context, text, style, width: width);
    }
    return math.max(height, ExploreBookItem.coverHeight) + _padding.vertical;
  }

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    const textLeft = ExploreBookItem.coverWidth + AppSpacing.lg;
    final textWidth = width - _padding.horizontal - textLeft;
    final marks = <SkeletonShape>[
      const SkeletonShape(
        Rect.fromLTWH(
          0,
          0,
          ExploreBookItem.coverWidth,
          ExploreBookItem.coverHeight,
        ),
      ),
    ];
    var y = 0.0;
    for (final (gap, text, style) in _lines(context)) {
      y += gap;
      final line = GroupedItemShape.text(
        context,
        text,
        style: style,
        width: textWidth,
      );
      marks.addAll(line.marksAt(Offset(textLeft, y)));
      y += line.height;
    }
    return GroupedItemShape(
      math.max(y, ExploreBookItem.coverHeight),
      marks: marks,
    ).padded(_padding);
  }

  @override
  Widget build(BuildContext context) {
    final book = pick.book;
    final row = PressInk(
      onTap: () {
        if (book.bookUrl.isEmpty || book.origin.isEmpty) {
          AppNotice.of(context).show('這本書的連結已無法使用，請重新搜尋書名');
          return;
        }
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => bookPage(
              AggregatedSearchBook(
                book: book,
                sources: book.sourceLabels.isNotEmpty
                    ? book.sourceLabels
                    : [book.originName ?? book.origin],
              ),
            ),
          ),
        );
      },
      child: Padding(
        padding: _padding,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            BookKindMark.onCover(
              book.bookKind,
              BookCoverWidget(
                coverUrl: book.cover?.url,
                origin: book.cover?.origin,
                bookName: context.zh(book.name),
                bookUrl: book.bookUrl,
                kind: book.bookKind,
                author: context.zh(book.author ?? ''),
                width: ExploreBookItem.coverWidth,
                height: ExploreBookItem.coverHeight,
                borderRadius: AppRadius.cardXs,
              ),
            ),
            const SizedBox(width: AppSpacing.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final (gap, text, style) in _lines(context)) ...[
                    if (gap > 0) SizedBox(height: gap),
                    UiText(text, translate: false, style: style),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return ownLayer ? RepaintBoundary(child: row) : row;
  }
}
