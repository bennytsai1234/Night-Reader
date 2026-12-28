import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_prompt.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_session.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/downloads/download_manager_page.dart';
import 'package:night_reader/features/replace_rule/ai_replace_rule_suggestion_view.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/features/source_manager/ai_repair/source_repair_page.dart'
    show aiInfoIcon, aiRepairStepIcon, aiRunMenuItems, repairRunControls;
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:share_plus/share_plus.dart';

import 'ai_shelf_ads_books_page.dart';
import 'ai_shelf_ads_run.dart';
import 'app_ai_shelf_ads_library.dart';

/// 開始時建立那一次；測試換掉它，不連真的 AI 服務。
typedef AiShelfAdsStart = AiShelfAdsRun Function({
  required String description,
  required List<String> bookUrls,
  required String preference,
  required AiService service,
});

/// AI 找廣告（ADR 0107）：開始前寫想去掉什麼、選抽查哪些書；開始後看做到
/// 哪裡；做完列候選規則，看過會刪掉的字、選好套用範圍、勾選後才儲存。
class AiShelfAdsPage extends StatefulWidget {
  const AiShelfAdsPage({
    super.key,
    this.run,
    this.description = '',
    this.settings,
    this.startRun,
    this.loadShelf,
  });

  /// 在跑或做完的那一次；開始前是 null。
  final AiShelfAdsRun? run;

  /// 先填好的描述。
  final String description;
  final AiRepairSettings? settings;
  final AiShelfAdsStart? startRun;
  final Future<AiShelfAdsShelf> Function()? loadShelf;

  @override
  State<AiShelfAdsPage> createState() => _AiShelfAdsPageState();
}

class _AiShelfAdsPageState extends State<AiShelfAdsPage> {
  late final TextEditingController _description = TextEditingController(
    text: widget.description,
  );
  AiShelfAdsRun? _run;
  AiShelfAdsShelf? _shelf;
  bool _shelfFailed = false;
  Set<String> _books = const {};
  AiService? _service;
  bool _starting = false;
  bool _saving = false;

  /// 這份結果勾了哪幾條；換一份結果就重算。
  AiShelfAdsSession? _checkedOf;
  final Set<int> _checked = {};
  AiReplaceRuleScope _scope = AiReplaceRuleScope.source;

  AiRepairSettings get _settings => widget.settings ?? AiRepairSettings();

  @override
  void initState() {
    super.initState();
    BackgroundWork.instance.addListener(_redraw);
    if (widget.run case final run?) {
      _run = run;
      _attach(run);
    } else {
      unawaited(_loadDraft());
    }
  }

  @override
  void dispose() {
    BackgroundWork.instance.removeListener(_redraw);
    _release();
    _description.dispose();
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  void _say(String message, {NoticeAction? action}) =>
      AppNotice.of(context).show(message, action: action);

  Future<void> _loadDraft() async {
    final service = await _settings.service();
    if (mounted) setState(() => _service = service);
    await _loadShelf();
  }

  Future<void> _loadShelf() async {
    if (_shelfFailed) setState(() => _shelfFailed = false);
    try {
      final shelf = await (widget.loadShelf ?? AppAiShelfAdsLibrary().shelf)();
      if (mounted) setState(() => _shelf = shelf);
    } catch (error, stack) {
      failureMessage('讀書架', error, stack);
      if (mounted) setState(() => _shelfFailed = true);
    }
  }

  /// 頁面看著這一次；推入動畫播完才開始（ADR 0018）。
  void _attach(AiShelfAdsRun run) {
    run
      ..attach()
      ..addListener(_redraw);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _run != run) return;
      final route = ModalRoute.of(context);
      run.route = route;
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

  void _release() {
    _run
      ?..removeListener(_redraw)
      ..detach();
    _run = null;
  }

  bool get _slotFree => backgroundWorkIdle() && aiShelfAdsRuns.canStartNew;

  bool get _canStart =>
      !_starting && _slotFree && (_shelf?.books.isNotEmpty ?? false);

  Future<void> _start() async {
    if (!_canStart) return;
    FocusScope.of(context).unfocus();
    setState(() => _starting = true);
    try {
      final service = await _settings.service();
      if (!mounted) return;
      if (service == null) {
        await _askForService();
        return;
      }
      final preference = await AiTaskPreference.replaceRule.load();
      // 讀設定的時候別的工作可能開始了。
      if (!mounted || !_slotFree) return;
      final run = (widget.startRun ?? _defaultRun)(
        description: _description.text.trim(),
        bookUrls: [..._books],
        preference: preference,
        service: service,
      );
      if (!aiShelfAdsRuns.adopt(run)) {
        run
          ..disposeWork()
          ..dispose();
        return;
      }
      setState(() => _run = run);
      _attach(run);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  static AiShelfAdsRun _defaultRun({
    required String description,
    required List<String> bookUrls,
    required String preference,
    required AiService service,
  }) => AiShelfAdsRun(
    AiShelfAdsSession(
      description: description,
      bookUrls: bookUrls,
      preference: preference,
      library: AppAiShelfAdsLibrary(),
      service: service,
      serviceLabel: aiShelfAdsServiceLabel(service),
    ),
  );

  Future<void> _askForService() async {
    final configure = await showAppConfirm(
      context: context,
      title: aiShelfAdsTitle,
      message: '還沒設定 AI 服務。',
      confirmLabel: '設定 AI 服務',
    );
    if (configure && mounted) await _openSettings();
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const AiRepairSettingsPage()),
    );
    final service = await _settings.service();
    if (mounted) setState(() => _service = service);
  }

  Future<void> _resume(AiShelfAdsRun run) async {
    if (!run.canResume) return;
    final service = await _settings.service();
    if (!mounted) return;
    if (service == null) {
      await _askForService();
      return;
    }
    await run.resume(
      confirmChange: (label) async =>
          mounted &&
          await showAppConfirm(
            context: context,
            title: '確認接續的 AI 服務',
            message: '目前的服務或模型有變，或無法核對先前的設定。繼續會把先前的對話和正文片段送到 $label。',
            confirmLabel: '繼續',
          ),
    );
  }

  Future<void> _pickBooks() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => AiShelfAdsBooksPage(
        books: _shelf?.books ?? const [],
        selected: _books,
        onChanged: (books) {
          if (mounted) setState(() => _books = books);
        },
      ),
    ),
  );

  /// 換一份結果時照警告重設勾選與範圍：沒有警告的先勾，範圍取最小的。
  void _syncResult(AiShelfAdsSession session) {
    if (identical(_checkedOf, session)) return;
    _checkedOf = session;
    _checked
      ..clear()
      ..addAll([
        for (final (i, item) in session.candidates.indexed)
          if (item.suggestion.isClean) i,
      ]);
    _scope = _hasOnlineBook(session)
        ? AiReplaceRuleScope.source
        : AiReplaceRuleScope.book;
  }

  static bool _hasOnlineBook(AiShelfAdsSession session) => session.candidates
      .any((item) => item.books.any((at) => !session.books[at].isLocal));

  /// 這條規則存進去的範圍，用 Legado 的寫法：改到的書源網址（本地書用書名）
  /// 或書名，用分號隔開；所有書是空的。
  static String? _scopeOf(
    AiShelfAdsSession session,
    AiReplaceRuleScope scope,
    AiShelfAdsCandidate item,
  ) => switch (scope) {
    AiReplaceRuleScope.all => null,
    AiReplaceRuleScope.book => {
      for (final at in item.books) session.books[at].name,
    }.join(';'),
    AiReplaceRuleScope.source => {
      for (final at in item.books)
        session.books[at].isLocal
            ? session.books[at].name
            : session.books[at].origin,
    }.join(';'),
  };

  Future<void> _pickScope(AiShelfAdsSession session) async {
    final picked = await pickAiReplaceRuleScope(
      context,
      selected: _scope,
      hasSource: _hasOnlineBook(session),
      hasBook: true,
    );
    if (picked != null && mounted) setState(() => _scope = picked);
  }

  Future<void> _save(AiShelfAdsRun run) async {
    final session = run.session;
    if (_saving || _checked.isEmpty) return;
    final picked = [
      for (final (i, item) in session.candidates.indexed)
        if (_checked.contains(i)) item,
    ];
    setState(() => _saving = true);
    try {
      final problem = await session.checkTogether(picked);
      if (!mounted) return;
      if (problem != null) {
        _say(problem);
        return;
      }
      final rules = aiShelfAdsRules(
        picked,
        scopeOf: (item) => _scopeOf(session, _scope, item),
      );
      final dao = getIt<ReplaceRuleDao>();
      final ids = await _append(dao, rules);
      run.settle();
      if (!mounted) return;
      final notices = AppNotice.of(context);
      notices.show(
        '已新增 ${ids.length} 條替換規則',
        action: (
          label: '復原',
          onPressed: () => unawaited(_undo(dao, ids, notices)),
        ),
      );
      if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
    } catch (error, stack) {
      if (mounted) _say(failureMessage('儲存規則', error, stack));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  static Future<List<int>> _append(
    ReplaceRuleDao dao,
    List<ReplaceRule> rules,
  ) => dao.transaction(
    () async => [for (final rule in rules) await dao.append(rule)],
  );

  static Future<void> _undo(
    ReplaceRuleDao dao,
    List<int> ids,
    AppNotice notices,
  ) async {
    try {
      await dao.deleteManyByIds(ids);
      notices.show('已復原');
    } catch (error, stack) {
      notices.show(failureMessage('復原', error, stack));
    }
  }

  /// 不要這份結果，回到開始頁；描述留著。
  Future<void> _again(AiShelfAdsRun run) async {
    if (run.hasPendingResult) {
      final discard = await showAppConfirm(
        context: context,
        title: '放棄這次找到的規則？',
        confirmLabel: '放棄',
        irreversible: true,
      );
      if (!discard || !mounted) return;
    }
    final description = run.session.description;
    run.settle();
    setState(() {
      _release();
      _checkedOf = null;
      _description.text = description;
    });
    await _loadDraft();
  }

  void _openPreview(AiShelfAdsSession session, AiShelfAdsCandidate item) =>
      unawaited(
        AppBottomSheet.showCustom<void>(
          context: context,
          isScrollControlled: true,
          builder: (context) => AiReplaceRuleDeletionPreview(
            suggestion: item.suggestion,
            onBack: () => Navigator.pop(context),
            chapterLabel: session.sample?.labelOf,
          ),
        ),
      );

  Future<void> _menu(String value, AiShelfAdsSession? session) async {
    switch (value) {
      case 'settings':
        await _openSettings();
      case 'copy' when session != null:
        await Clipboard.setData(ClipboardData(text: session.log.summary));
        if (mounted) _say('已複製摘要');
      case 'share' when session != null:
        final file = await session.log.file();
        if (file == null) {
          if (mounted) _say('完整紀錄沒有存成檔案');
          return;
        }
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(file.path, mimeType: 'text/plain')],
            subject: 'AI 找廣告紀錄',
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final run = _run;
    final session = run?.session;
    final empty = run == null ? _emptyState() : null;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassNavHeader(
        title: aiShelfAdsTitle,
        actions: [
          GlassMenuButton<String>(
            entriesBuilder: (_) => aiRunMenuItems(hasLog: session != null),
            onSelected: (value) => unawaited(_menu(value, session)),
          ),
        ],
      ),
      body: empty != null
          ? Builder(
              builder: (context) => Padding(
                padding: EdgeInsets.only(
                  top: MediaQuery.paddingOf(context).top,
                ),
                child: empty,
              ),
            )
          : GroupedListView(
              children: run == null || session == null
                  ? _draft()
                  : run.isFinished
                  ? _result(run, session)
                  : _running(run, session),
            ),
    );
  }

  /// 沒有可以抽查的書：說原因，給一個能接著做的地方。
  Widget? _emptyState() {
    if (_shelfFailed) {
      return AppStateView(
        icon: Icons.error_outline_rounded,
        title: '書架載入失敗',
        tone: AppStateTone.error,
        actions: [
          AppStateAction(
            label: '重試',
            icon: Icons.refresh_rounded,
            onPressed: () => unawaited(_loadShelf()),
          ),
        ],
      );
    }
    final empty = _shelf?.empty;
    if (empty == null) return null;
    return AppStateView(
      icon: Icons.menu_book_rounded,
      title: switch (empty) {
        AiShelfAdsEmpty.noNovel => '書架還沒有小說',
        AiShelfAdsEmpty.rulesOff => '書架上的小說都關了替換規則',
        AiShelfAdsEmpty.noContent => '還沒有已下載的章節',
      },
      actions: [
        if (empty == AiShelfAdsEmpty.noContent)
          AppStateAction(
            label: '背景下載佇列',
            icon: Icons.download_rounded,
            onPressed: () => unawaited(
              Navigator.of(context)
                  .push(
                    MaterialPageRoute<void>(
                      builder: (_) => const DownloadManagerPage(),
                    ),
                  )
                  .then((_) => mounted ? _loadShelf() : null),
            ),
          )
        else
          AppStateAction(
            label: '回到書架',
            icon: Icons.menu_book_rounded,
            onPressed: () =>
                Navigator.of(context).popUntil((route) => route.isFirst),
          ),
      ],
    );
  }

  Widget? _sentToRow(String? label, {Widget? leading}) =>
      label == null || label.isEmpty
      ? null
      : GroupedRow(
          leading: leading,
          title: '送到',
          value: label,
          translateValue: false,
          showChevron: false,
        );

  List<Widget> _draft() {
    final service = _service;
    return [
      GroupedSection(
        children: [
          GroupedTextFieldRow(
            controller: _description,
            hintText: '想去掉什麼，例如：$aiShelfAdsDefaultDescription',
            keyboardType: TextInputType.multiline,
            minLines: 3,
            maxLines: 6,
          ),
        ],
      ),
      GroupedSection(
        children: [
          GroupedRow(
            title: '抽查的書',
            value: _books.isEmpty ? '自動挑選' : '${_books.length} 本',
            enabled: _shelf != null,
            onTap: _shelf == null ? null : () => unawaited(_pickBooks()),
          ),
        ],
      ),
      GroupedSection(
        children: [
          ?_sentToRow(service == null ? null : aiShelfAdsServiceLabel(service)),
          GroupedRow(
            title: '開始找',
            accent: true,
            showChevron: false,
            enabled: _canStart,
            onTap: _canStart ? () => unawaited(_start()) : null,
          ),
        ],
      ),
    ];
  }

  Widget _descriptionRow(AiShelfAdsSession session, {Widget? leading}) {
    final typed = session.description.trim();
    return GroupedRow(
      leading: leading,
      // 使用者自己寫的描述照原文（ADR 0066）。
      translateTitle: typed.isEmpty,
      title: typed.isEmpty ? aiShelfAdsDefaultDescription : typed,
      showChevron: false,
      maxTitleLines: 3,
    );
  }

  List<Widget> _running(AiShelfAdsRun run, AiShelfAdsSession session) => [
    GroupedSection(
      children: [
        _descriptionRow(
          session,
          leading: aiInfoIcon(context, Icons.auto_awesome_outlined),
        ),
        for (final stage in session.stages)
          GroupedRow(
            leading: aiRepairStepIcon(context, stage.state),
            title: stage.title,
            subtitle: stage.detail,
            showChevron: false,
            maxSubtitleLines: 2,
          ),
        if (run.isPaused)
          GroupedRow(
            leading: aiInfoIcon(context, Icons.pause_circle_rounded),
            title: '已暫停',
            subtitle: session.interrupted ? 'AI 服務中斷，請稍後繼續或檢查服務設定' : null,
            maxSubtitleLines: 3,
            showChevron: false,
          ),
        ?_sentToRow(
          session.serviceLabel,
          leading: aiInfoIcon(context, Icons.send_rounded),
        ),
      ],
    ),
    GroupedSection(
      children: repairRunControls(run, onResume: () => _resume(run)),
    ),
  ];

  List<Widget> _result(AiShelfAdsRun run, AiShelfAdsSession session) {
    _syncResult(session);
    final candidates = session.candidates;
    final sample = session.sample;
    return [
      GroupedSection(
        children: [
          _descriptionRow(session),
          if (sample != null && sample.chapters.isNotEmpty)
            GroupedRow(
              title: '抽查了',
              value: session.reading.detail,
              showChevron: false,
            ),
        ],
      ),
      if (candidates.isEmpty)
        GroupedSection(
          children: [
            GroupedRow(
              title: switch (session.outcome) {
                AiShelfAdsOutcome.nothing => '沒有找到',
                AiShelfAdsOutcome.stopped => '已結束',
                AiShelfAdsOutcome.found => '找到的規則都不能用',
                _ => session.failure ?? '沒有做完',
              },
              showChevron: false,
              maxTitleLines: 6,
            ),
            for (final failure in session.failures)
              GroupedRow(title: failure, showChevron: false),
          ],
        )
      else
        GroupedSection(
          children: [
            GroupedRow(
              title: '套用範圍',
              value: context.ui(_scope.label),
              translateValue: false,
              subtitle: _scope == AiReplaceRuleScope.all ? '只在抽查的書試套' : null,
              onTap: () => unawaited(_pickScope(session)),
              enabled: !_saving,
            ),
            for (final (i, item) in candidates.indexed)
              aiReplaceRuleSuggestionRow(
                context,
                item.suggestion,
                books: item.books.length,
                checked: _checked.contains(i),
                enabled: !_saving,
                onOpen: () => _openPreview(session, item),
                onChecked: (checked) => setState(
                  () => checked ? _checked.add(i) : _checked.remove(i),
                ),
              ),
            for (final failure in session.failures)
              GroupedRow(title: failure, showChevron: false),
            // 收窄到一半 AI 沒接上：先前試套過的照樣能存，原因也要看得到。
            if (session.failure case final failure?)
              GroupedRow(title: failure, showChevron: false, maxTitleLines: 6),
          ],
        ),
      GroupedSection(
        children: [
          if (candidates.isNotEmpty)
            GroupedRow(
              title: _saving
                  ? '儲存中…'
                  : _checked.isEmpty
                  ? '儲存'
                  : '儲存 ${_checked.length} 條',
              accent: true,
              showChevron: false,
              enabled: !_saving && _checked.isNotEmpty,
              onTap: _saving || _checked.isEmpty
                  ? null
                  : () => unawaited(_save(run)),
            ),
          GroupedRow(
            title: '重新找',
            showChevron: false,
            enabled: !_saving,
            onTap: _saving ? null : () => unawaited(_again(run)),
          ),
        ],
      ),
    ];
  }
}
