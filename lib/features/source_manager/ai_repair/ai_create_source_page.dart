import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/popups/discard_changes_scope.dart';
import 'package:night_reader/core/ai_repair/ai_create_prompt.dart';
import 'package:night_reader/core/ai_repair/ai_repair_session.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/source_site.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_repair_page.dart';
import 'ai_repair_settings_page.dart';
import 'ai_task_preference_row.dart';
import 'repair_runs.dart';

/// 書源管理「加入書源 → 從網站建立（AI）」：有一件正在建立、或建好還沒看過
/// 結果時推回那一頁（ADR 0058），不然推輸入頁（ADR 0082）。
Future<void> openAiCreateSource(
  BuildContext context, {
  RepairRuns? runs,
  String? url,
  String? sample,
  String? description,
}) async {
  final repairs = runs ?? RepairRuns.instance;
  final navigator = Navigator.of(context);
  if (repairs.current case final SingleRepairRun current
      when current.creating && !current.isDone) {
    await navigator.push(current.pageRoute());
    return;
  }
  if (!canAiCreateSource()) return;
  await navigator.push(
    MaterialPageRoute<void>(
      builder: (_) => AiCreateSourcePage(
        runs: runs,
        url: url,
        sample: sample,
        description: description,
      ),
    ),
  );
}

/// 網址沒寫開頭時補上 https://；不是 http(s) 網站、或網址裡夾著帳密時是
/// null。
String? aiCreateUrl(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;
  final hasScheme = RegExp(r'^[a-z][a-z0-9+.-]*://', caseSensitive: false);
  if (hasScheme.hasMatch(trimmed) &&
      !RegExp(r'^https?://', caseSensitive: false).hasMatch(trimmed)) {
    return null;
  }
  final url = RegExp(r'^https?://', caseSensitive: false).hasMatch(trimmed)
      ? trimmed
      : 'https://$trimmed';
  // 網址裡夾帳密（https://名稱:密碼@網站）不收：網址會送給 AI、寫進書源說明。
  if (Uri.tryParse(url)?.userInfo.isNotEmpty ?? true) return null;
  return aiCreateBlankSource(url) == null ? null : url;
}

/// AI 建立書源的輸入頁：網址與選填
/// 的樣本書名，按「開始建立」換成建立的頁面（[AiRepairPage]）。
class AiCreateSourcePage extends StatefulWidget {
  const AiCreateSourcePage({
    super.key,
    this.settings,
    this.runs,
    this.sources,
    this.url,
    this.sample,
    this.description,
  });

  final String? url;
  final String? sample;
  final String? description;

  final AiRepairSettings? settings;
  final RepairRuns? runs;

  /// 現有的書源；測試換掉它，不讀資料庫。
  final Future<List<BookSource>> Function()? sources;

  @override
  State<AiCreateSourcePage> createState() => _AiCreateSourcePageState();
}

class _AiCreateSourcePageState extends State<AiCreateSourcePage> {
  final TextEditingController _url = TextEditingController();
  final TextEditingController _title = TextEditingController();
  AiService? _service;
  SharedPreferences? _prefs;

  /// 正在開始建立；不能離開，也不能再按。
  final ValueNotifier<bool> _starting = ValueNotifier(false);

  /// 能不能開始、離開要不要先問，看這些；打字時只重建看它們的那兩處
  /// （ADR 0037）。
  late final Listenable _changes = Listenable.merge([
    _url,
    _title,
    _starting,
    BackgroundWork.instance,
  ]);

  AiRepairSettings get _settings => widget.settings ?? AiRepairSettings();
  RepairRuns get _runs => widget.runs ?? RepairRuns.instance;

  @override
  void initState() {
    super.initState();
    _url.text = widget.url ?? '';
    _title.text = widget.sample ?? '';
    unawaited(_loadService());
  }

  Future<void> _loadService() async {
    final service = await _settings.service();
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _service = service;
      _prefs = prefs;
    });
  }

  @override
  void dispose() {
    _url.dispose();
    _title.dispose();
    _starting.dispose();
    super.dispose();
  }

  void _say(String message) {
    AppNotice.of(context).show(message);
  }

  /// 背景工作的位置空著、也沒有還沒看過結果的那一件（ADR 0058）。
  bool get _slotFree => backgroundWorkIdle() && _runs.canStartNew;

  bool get _canStart =>
      !_starting.value && _url.text.trim().isNotEmpty && _slotFree;

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const AiRepairSettingsPage()),
    );
    await _loadService();
  }

  Future<void> _start() async {
    if (!_canStart) return;
    FocusScope.of(context).unfocus();
    final url = aiCreateUrl(_url.text);
    if (url == null) {
      _say('讀不出網址，要是 http 或 https 開頭的網站');
      return;
    }
    _starting.value = true;
    try {
      final service = await _settings.service();
      if (!mounted) return;
      if (service == null) {
        final go = await showAppConfirm(
          context: context,
          title: 'AI 建立書源',
          message: '還沒設定 AI 服務。',
          confirmLabel: '設定 AI 服務',
        );
        if (go && mounted) await _openSettings();
        return;
      }
      final blank = aiCreateBlankSource(url)!;
      if (!await _confirmSameSite(blank) || !mounted) return;
      final preference = await AiTaskPreference.create.load();
      if (!mounted) return;
      // 讀設定、問使用者的時候別的工作可能開始了。
      if (!_slotFree) return;
      final session = AiRepairSession(
        source: blank,
        service: service,
        create: (url: url, sampleTitle: _title.text.trim()),
        preference: preference,
      );
      session.job.request = widget.description;
      final run = SingleRepairRun(session);
      if (!_runs.adopt(run)) {
        run
          ..disposeWork()
          ..dispose();
        return;
      }
      unawaited(Navigator.of(context).pushReplacement(run.pageRoute()));
    } finally {
      if (mounted) _starting.value = false;
    }
  }

  /// 已經有同一個網站的書源時先問（ADR 0082）：可能是另一類（例如有聲小說
  /// 站），所以可以仍然建立。傳回要不要接著建立。
  Future<bool> _confirmSameSite(BookSource blank) async {
    final all = await (widget.sources ?? getIt<BookSourceDao>().getAll)();
    final key = siteKey(blank);
    final same = all.where((source) => siteKey(source) == key).firstOrNull;
    if (same == null || !mounted) return true;
    return showAppConfirm(
      context: context,
      title: 'AI 建立書源',
      message: '已經有同網站的書源「${same.bookSourceName}」。',
      confirmLabel: '仍然建立',
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _changes,
      builder: (context, page) => DiscardChangesScope(
        dirty: _url.text.isNotEmpty || _title.text.isNotEmpty,
        blocked: _starting.value,
        child: page!,
      ),
      child: _buildPage(context),
    );
  }

  Widget _buildPage(BuildContext context) {
    final service = _service;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassNavHeader(
        title: 'AI 建立書源',
        actions: [
          GlassMenuButton<String>(
            entriesBuilder: (_) => const [
              GlassMenuItem(
                value: 'settings',
                icon: Icons.tune_rounded,
                label: 'AI 服務設定',
              ),
            ],
            onSelected: (_) => unawaited(_openSettings()),
          ),
        ],
      ),
      body: GroupedListView(
        children: [
          GroupedSection(
            children: [
              if (widget.description case final description?)
                GroupedRow(
                  title: description,
                  translateTitle: false,
                  showChevron: false,
                  maxTitleLines: 5,
                ),
              GroupedTextFieldRow(
                controller: _url,
                hintText: '網站網址',
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
              ),
              GroupedTextFieldRow(
                controller: _title,
                hintText: '站上的一本書名（選填）',
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => unawaited(_start()),
              ),
            ],
          ),
          GroupedSection(
            children: [
              AiTaskPreferenceRow(AiTaskPreference.create, prefs: _prefs),
            ],
          ),
          GroupedSection(
            children: [
              if (service != null)
                GroupedRow(
                  title: '送到',
                  value:
                      '${Uri.tryParse(service.baseUrl)?.host ?? service.baseUrl}'
                      ' · ${service.model}',
                  translateValue: false,
                  showChevron: false,
                ),
              _StartRow(
                changes: _changes,
                canStart: () => _canStart,
                onStart: () => unawaited(_start()),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 「開始建立」：能不能按跟著 [changes] 換。
class _StartRow extends StatelessWidget
    implements GroupedRowLike, GroupedSkeletonItem {
  const _StartRow({
    required this.changes,
    required this.canStart,
    required this.onStart,
  });

  final Listenable changes;
  final bool Function() canStart;
  final VoidCallback onStart;

  GroupedRow _row() {
    final enabled = canStart();
    return GroupedRow(
      title: '開始建立',
      accent: true,
      showChevron: false,
      enabled: enabled,
      onTap: enabled ? onStart : null,
    );
  }

  @override
  bool get hasLeading => false;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => _row().skeletonShape(context, width: width);

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: changes, builder: (_, _) => _row());
}
