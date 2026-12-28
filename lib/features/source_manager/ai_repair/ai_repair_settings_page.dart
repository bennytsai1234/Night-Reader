import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/features/assistant/assistant_page.dart';
import 'package:night_reader/core/ai_repair/ai_connection_check.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_task_preference_row.dart';

/// 「會送出什麼」面板：與 `PRIVACY.md`、App 的「隱私說明」同一件事
/// （ADR 0054、0060、0082、0091），依 AI 功能說明。
const List<HelpSection> aiSentSections = [
  (
    heading: '在「對話助手」按「送出」時送出',
    items: [
      '這次與先前的要求、處理結果摘要，以及查詢的設定值',
      '書架上的書名、作者和正文不會自動送出。請勿在要求裡填入帳密。',
      '交給其他 AI 任務時，會帶入這次的描述，按各任務的範圍送出。',
    ],
  ),
  (
    heading: '按「AI 修復」或「修復異常書源」時送出',
    items: [
      '書源的 JSON（不含校驗加的標記）',
      '你寫的修書源偏好',
      '一次書源校驗的結果',
      '試抓的除錯紀錄與抓到了哪些網頁（網址與大小）',
      'AI 要求再試抓、看網頁、讀一段、找字、試解析或跑程式時，那一次的結果',
      '試抓的網頁可能含網站上的個人化內容（例如登入後才看得到的書單）',
    ],
  ),
  (
    heading: '修書源時不送',
    items: ['登入資料（登入表單填的內容、登入標頭）', 'Cookie 的值（只列名稱）', '書源變數'],
  ),
  (
    heading: '按「從網站建立（AI）」再按「開始建立」時送出',
    items: [
      '你貼的網址、填的樣本書名、建立書源偏好與那一頁的內容',
      'AI 要求看網頁、讀一段、找字、試解析、試抓或跑程式時，那一次的結果',
      'Cookie 的值不送（只列名稱）',
    ],
  ),
  (
    heading: '按「AI 找書」再按「開始找書」時送出',
    items: [
      '你寫的描述、找書偏好、選的深度與「不想看的」清單',
      '這段找書對話的隨機識別碼（只送給支援的服務）',
      '補充條件或中斷後繼續時，先前的對話',
      'AI 要求搜尋、看詳情、讀章節、看發現頁或書架時，那一次的結果',
      '書架與閱讀紀錄的書名、作者、類別、讀了多久與讀到哪一章（含讀過、已移出書架的書）',
      '書源給的分類與簡介開頭（自己改寫的簡介不送）',
      '查作品的各地譯名時，作品名稱送到中文維基百科',
    ],
  ),
  (heading: '找書時不送', items: ['書源的登入資料、Cookie 的值與書源變數']),
  (
    heading: '按「AI 找替換規則」時送出',
    items: [
      '書名與書源名稱（本地書填「本地書」）',
      '你寫的找替換規則偏好',
      '選到的文字（最多 6,000 字）與前後各最多 3,000 字',
      '這本書已存其他章的檢查章數、相似處數，以及最多 10 個相似片段（各最多 200 字，附章節序號）',
      '請 AI 修正時，每條規則最多 3 個可能誤刪的片段（各最多 200 字，附章節序號與試套警告）',
    ],
  ),
  (
    heading: '在「AI 找廣告」按「開始找」時送出',
    items: [
      '你寫的要求與找替換規則偏好',
      '最多 12 本小說的書名與書源名稱（本地書填「本地書」）',
      '每本最多 2 章已存正文的片段（每章最多約 1,800 字，附章節序號）',
      '每本最多 8 行在好幾章重複出現的字（各最多 80 字）',
      '請 AI 修正時的試套結果，每條規則最多 3 個可能誤刪的片段（各最多 200 字，附書名與章節序號）',
      '暫停後繼續時，先前的對話',
    ],
  ),
  (heading: '找替換規則與找廣告時不送', items: ['已知的書源登入資料、Cookie 的值與書源變數', '插圖與本地檔案路徑']),
  (heading: null, items: ['送出的內容由那個服務依它自己的政策處理，夜讀不經手']),
];

/// 「找書的模型」選單裡「同修書源」那一項的值（空字串是自己輸入）。
const String _sameAsRepair = '\u0000same';

/// AI 服務設定：常用服務、服務網址、
/// 金鑰、模型（從服務列出的清單選）、找書的模型、思考程度、同時修幾個網站，
/// 一改就存。
class AiRepairSettingsPage extends StatefulWidget {
  const AiRepairSettingsPage({
    super.key,
    this.settings,
    this.listModels,
    this.onCopyToAi,
    this.showAssistant = true,
  });

  /// 從對話助手或開著的閱讀器進來時不再列「對話助手」：前者已經在底下，
  /// 後者正在讀的這本不會跟著助手改的設定重排。
  final bool showAssistant;

  final AiRepairSettings? settings;

  /// 從還沒設定服務的「AI 修復」進來時給：最下面多一列「改用複製給 AI」，
  /// 點了不設定服務、改用剪貼簿修同一個書源。
  final ValueChanged<String>? onCopyToAi;

  /// 向服務要模型清單；沒給時用 [AiChatClient.listModels]（測試換掉它）。
  final Future<List<String>> Function(AiService service)? listModels;

  @override
  State<AiRepairSettingsPage> createState() => _AiRepairSettingsPageState();
}

class _AiRepairSettingsPageState extends State<AiRepairSettingsPage> {
  final TextEditingController _url = TextEditingController();
  final TextEditingController _key = TextEditingController();
  late final AiRepairSettings _settings = widget.settings ?? AiRepairSettings();
  bool _loaded = false;
  bool _revealed = false;
  bool _testing = false;
  bool _listing = false;

  /// 服務換了（選了別的常用服務、改了網址或金鑰）就加一：還在等的模型清單
  /// 回來時已經是舊服務的，丟掉（程式審查：選了會把舊服務的模型寫進新服務）。
  int _serviceVersion = 0;

  String _model = '';

  /// 找書的模型；空字串是同修書源的模型（ADR 0060）。
  String _findModel = '';

  /// 思考程度（[aiEfforts] 的值）。
  String _effort = '';

  int _concurrency = aiDefaultConcurrency;

  SharedPreferences? _prefs;

  AiService get _service => (
    baseUrl: _url.text.trim(),
    apiKey: _key.text.trim(),
    model: _model,
    effort: _effort,
  );

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final saved = await _settings.read();
      _url.text = saved.baseUrl;
      _key.text = saved.apiKey;
      _model = saved.model;
      _findModel = await _settings.findModel();
      _effort = saved.effort;
      _concurrency = await _settings.concurrency();
      _prefs = await SharedPreferences.getInstance();
    } catch (error, stack) {
      AppLog.e('讀 AI 服務設定失敗', error: error, stackTrace: stack);
    } finally {
      if (mounted) setState(() => _loaded = true);
    }
  }

  /// 一改就存：打開這一頁的地方在頁面一關上（返回動畫還沒播完）就讀服務、
  /// 更新「送到」，等到頁面拆掉才存會讀到改前的。
  void _save() {
    if (_loaded) unawaited(_settings.save(_service, findModel: _findModel));
  }

  @override
  void dispose() {
    _url.dispose();
    _key.dispose();
    super.dispose();
  }

  void _say(String message) {
    AppNotice.of(context).show(message);
  }

  bool _openingAssistant = false;

  Future<void> _openAssistant() async {
    if (_openingAssistant) return;
    _openingAssistant = true;
    FocusScope.of(context).unfocus();
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => AssistantPage(settings: _settings),
        ),
      );
      final concurrency = await _settings.concurrency();
      if (mounted) setState(() => _concurrency = concurrency);
    } finally {
      _openingAssistant = false;
    }
  }

  /// 思考程度：低的回得快、可能比較常走錯方向；服務預設不送這個參數。
  Future<void> _pickEffort(BuildContext rowContext) async {
    FocusScope.of(context).unfocus();
    final picked = await showGlassMenu<String>(
      context: rowContext,
      anchor: globalRectOf(rowContext),
      entries: [
        for (final MapEntry(key: value, value: label) in aiEfforts.entries)
          GlassMenuItem(value: value, label: label, checked: value == _effort),
      ],
    );
    if (picked == null || !mounted) return;
    setState(() => _effort = picked);
    _save();
  }

  Future<void> _pickPreset(BuildContext rowContext) async {
    FocusScope.of(context).unfocus();
    final current = aiServicePresetOf(_url.text);
    final picked = await showGlassMenu<String>(
      context: rowContext,
      anchor: globalRectOf(rowContext),
      entries: [
        for (final preset in aiServicePresets)
          GlassMenuItem(
            value: preset.name,
            label: preset.name,
            checked: identical(preset, current),
          ),
        const GlassMenuDivider(),
        GlassMenuItem(value: '', label: '自己填網址', checked: current == null),
      ],
    );
    if (picked == null || !mounted) return;
    if (picked.isEmpty) {
      setState(() {
        _serviceVersion++;
        _url.clear();
      });
      _save();
      return;
    }
    final preset = aiServicePresets.firstWhere((p) => p.name == picked);
    if (identical(preset, current)) return;
    // 換了服務，原本的模型多半不在新服務上：有實測過的就填它，沒有的讓
    // 使用者從新服務列出的模型選。
    setState(() {
      _serviceVersion++;
      _url.text = preset.baseUrl;
      _model = preset.model ?? '';
      _findModel = '';
    });
    _save();
  }

  /// 模型從服務列出的清單選；列不出來（網址錯、服務不給清單）或清單裡沒有
  /// 時，自己輸入。[find] 是選找書的模型：多一項「同修書源」。
  Future<void> _pickModel(BuildContext rowContext, {bool find = false}) async {
    final current = find ? _findModel : _model;
    void choose(String model) {
      find ? _findModel = model : _model = model;
      _save();
    }

    FocusScope.of(context).unfocus();
    final service = _service;
    if (service.baseUrl.isEmpty) {
      _say('先選服務或填服務網址');
      return;
    }
    setState(() => _listing = true);
    final version = _serviceVersion;
    List<String> models = const [];
    try {
      models = await (widget.listModels ?? _listModels)(service);
    } catch (error, stackTrace) {
      if (mounted) _say(failureMessage('取得模型清單', error, stackTrace));
    } finally {
      if (mounted) setState(() => _listing = false);
    }
    if (!mounted || !rowContext.mounted || version != _serviceVersion) return;
    final picked = models.isEmpty
        ? ''
        : await showGlassMenu<String>(
            context: rowContext,
            anchor: globalRectOf(rowContext),
            entries: [
              for (final model in models)
                GlassMenuItem(
                  value: model,
                  label: model,
                  checked: model == current,
                ),
              const GlassMenuDivider(),
              if (find)
                GlassMenuItem(
                  value: _sameAsRepair,
                  label: '同修書源',
                  checked: current.isEmpty,
                ),
              const GlassMenuItem(value: '', label: '自己輸入模型名稱'),
            ],
          );
    if (picked == null || !mounted || version != _serviceVersion) return;
    if (picked == _sameAsRepair) {
      setState(() => choose(''));
      return;
    }
    if (picked.isNotEmpty) {
      setState(() => choose(picked));
      return;
    }
    final typed = await showAppPrompt(
      context: context,
      title: '模型名稱',
      initialText: current,
      // 找書的模型空著就是和修書源用同一個。
      hintText: find ? '同修書源' : null,
      allowEmpty: find,
    );
    if (typed != null && mounted && version == _serviceVersion) {
      setState(() => choose(typed));
    }
  }

  static Future<List<String>> _listModels(AiService service) =>
      AiChatClient(service).listModels();

  Future<void> _pickConcurrency(BuildContext rowContext) async {
    FocusScope.of(context).unfocus();
    final picked = await showGlassMenu<int>(
      context: rowContext,
      anchor: globalRectOf(rowContext),
      entries: [
        for (final value in aiConcurrencyChoices)
          GlassMenuItem(
            value: value,
            label: '$value 個',
            checked: value == _concurrency,
          ),
      ],
    );
    if (picked == null || !mounted) return;
    setState(() => _concurrency = picked);
    unawaited(_settings.saveConcurrency(picked));
  }

  /// 修書源的模型與找書的模型都驗：找書另選的模型不一定支援工具呼叫；只填
  /// 了其中一個也能測。
  Set<String> get _modelsToTest => {
    for (final model in [_model, _findModel])
      if (model.isNotEmpty) model,
  };

  bool get _canTest =>
      !_testing && _service.baseUrl.isNotEmpty && _modelsToTest.isNotEmpty;

  Future<void> _test() async {
    final service = _service;
    final models = _modelsToTest;
    FocusScope.of(context).unfocus();
    setState(() => _testing = true);
    try {
      for (final model in models) {
        await verifyAiToolConnection(
          AiChatClient((
            baseUrl: service.baseUrl,
            apiKey: service.apiKey,
            model: model,
            effort: service.effort,
          )),
        );
      }
      if (mounted) _say('連線與工具呼叫正常：${models.join('、')}');
    } catch (error, stackTrace) {
      if (mounted) _say(failureMessage('測試連線', error, stackTrace));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const GlassNavHeader(title: 'AI 服務'),
      body: GroupedListView(
        ready: _loaded,
        children: [
          GroupedSection(
            children: [
              Builder(
                builder: (rowContext) => GroupedRow(
                  title: '常用服務',
                  value: aiServicePresetOf(_url.text)?.name ?? '自己填網址',
                  showChevron: false,
                  onTap: () => unawaited(_pickPreset(rowContext)),
                ),
              ),
              GroupedTextFieldRow(
                label: '服務網址',
                onChanged: (_) {
                  setState(() => _serviceVersion++);
                  _save();
                },
                controller: _url,
                hintText: 'https://api.openai.com/v1',
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
              ),
              GroupedTextFieldRow(
                label: '金鑰',
                controller: _key,
                onChanged: (_) {
                  _serviceVersion++;
                  _save();
                },
                obscureText: !_revealed,
                keyboardType: TextInputType.visiblePassword,
                textInputAction: TextInputAction.done,
                suffix: PasswordRevealButton(
                  revealed: _revealed,
                  onPressed: () => setState(() => _revealed = !_revealed),
                ),
              ),
              Builder(
                builder: (rowContext) => GroupedRow(
                  title: '模型',
                  value: _listing
                      ? '讀取中…'
                      : _model.isEmpty
                      ? '選擇'
                      : _model,
                  showChevron: false,
                  enabled: !_listing,
                  onTap: () => unawaited(_pickModel(rowContext)),
                ),
              ),
              Builder(
                builder: (rowContext) => GroupedRow(
                  title: '找書的模型',
                  value: _listing
                      ? '讀取中…'
                      : _findModel.isEmpty
                      ? '同修書源'
                      : _findModel,
                  showChevron: false,
                  enabled: !_listing,
                  onTap: () => unawaited(_pickModel(rowContext, find: true)),
                ),
              ),
              Builder(
                builder: (rowContext) => GroupedRow(
                  title: '思考程度',
                  value: aiEfforts[_effort],
                  showChevron: false,
                  onTap: () => unawaited(_pickEffort(rowContext)),
                ),
              ),
              Builder(
                builder: (rowContext) => GroupedRow(
                  title: '同時修幾個網站',
                  value: '$_concurrency',
                  showChevron: false,
                  onTap: () => unawaited(_pickConcurrency(rowContext)),
                ),
              ),
            ],
          ),
          // 找書與建立書源的偏好在各自的開始頁；這兩件一按就開始，沒有那一頁。
          GroupedSection(
            children: [
              AiTaskPreferenceRow(AiTaskPreference.repair, prefs: _prefs),
              AiTaskPreferenceRow(AiTaskPreference.replaceRule, prefs: _prefs),
            ],
          ),
          GroupedSection(
            children: [
              if (widget.showAssistant &&
                  _url.text.trim().isNotEmpty &&
                  _model.isNotEmpty)
                GroupedRow(title: '對話助手', onTap: _openAssistant),
              GroupedHelpRow(title: '會送出什麼', sections: aiSentSections),
            ],
          ),
          GroupedSection(
            children: [
              GroupedRow(
                title: _testing ? '連線中…' : '測試連線',
                accent: true,
                showChevron: false,
                enabled: _canTest,
                onTap: _canTest ? () => unawaited(_test()) : null,
              ),
            ],
          ),
          if (widget.onCopyToAi case final copyToAi?)
            GroupedSection(
              children: [
                GroupedRow(
                  title: '改用複製給 AI',
                  accent: true,
                  showChevron: false,
                  onTap: switch (_prefs) {
                    final prefs? => () => copyToAi(
                      maskPreferenceKey(
                        AiTaskPreference.repair.read(prefs),
                        _service.apiKey,
                      ),
                    ),
                    null => null,
                  },
                ),
              ],
            ),
        ],
      ),
    );
  }
}
