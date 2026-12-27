import 'dart:async';

import 'package:flutter/material.dart';

import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/taxonomy/book_classification_settings.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

/// 書架 AI 分類開關：預設關；需要已設定 AI 服務，開啟前明確告知送出資料。
class AiBookClassificationTile extends StatefulWidget
    implements GroupedSkeletonItem {
  const AiBookClassificationTile({super.key, this.settings, this.aiSettings});

  final BookClassificationSettings? settings;
  final AiRepairSettings? aiSettings;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedSwitchRow(
    title: '書架 AI 分類',
    value: false,
    onChanged: (_) {},
  ).skeletonShape(context, width: width);

  @override
  State<AiBookClassificationTile> createState() =>
      _AiBookClassificationTileState();
}

class _AiBookClassificationTileState extends State<AiBookClassificationTile> {
  late final BookClassificationSettings _settings =
      widget.settings ?? BookClassificationSettings();
  late final AiRepairSettings _aiSettings =
      widget.aiSettings ?? AiRepairSettings();
  bool _enabled = false;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final value = await _settings.aiClassificationEnabled();
    if (!mounted) return;
    setState(() {
      _enabled = value;
      _loaded = true;
    });
  }

  Future<void> _onChanged(bool value) async {
    if (!value) {
      await _settings.setAiClassification(enabled: false, consent: false);
      if (!mounted) return;
      setState(() => _enabled = false);
      return;
    }
    final service = await _aiSettings.findService();
    if (!mounted) return;
    if (service == null) {
      await showAppAlert<bool>(
        context: context,
        title: '先設定 AI 服務',
        message: '書架 AI 分類會用你自己的 OpenAI 相容服務。請先在上面的「AI 服務」填好網址、金鑰與模型，再回來開啟。',
        actions: const [
          AppAlertAction(label: '知道了', value: false, isDefault: true),
        ],
      );
      return;
    }
    final agreed = await showAppAlert<bool>(
      context: context,
      title: '開啟書架 AI 分類？',
      message:
          '開啟後，書架背景補全會把缺少分類或低信心的書（一次最多 10 本）送到你設定的 AI 服務：'
          '書名、作者、簡介開頭（最多 280 字）、書源給的分類、檔名（只對本地書）與共用分類表；連載狀態未知時也會送書名、作者、書源分類與最新章節標題。'
          '不會送章節正文、本地檔案路徑、Cookie、書源金鑰或登入資料；'
          '你手動改過並鎖定的分類/狀態不會被覆蓋，可隨時在這裡關閉。',
      actions: const [
        AppAlertAction(label: '取消', value: false),
        AppAlertAction(label: '同意並開啟', value: true, isDefault: true),
      ],
    );
    final allow = agreed == true;
    await _settings.setAiClassification(enabled: allow, consent: allow);
    if (!mounted) return;
    setState(() => _enabled = allow);
  }

  @override
  Widget build(BuildContext context) {
    return GroupedSwitchRow(
      title: '書架 AI 分類',
      value: _enabled,
      enabled: _loaded,
      onChanged: (value) => unawaited(_onChanged(value)),
    );
  }
}
