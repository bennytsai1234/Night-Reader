import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_groups.dart';
import 'package:night_reader/features/reader/screen/reader_device_channel.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:provider/provider.dart';

import 'mine_words_page.dart';
import 'settings_provider.dart';

/// 閱讀偏好：完整的排版、版面、頁首頁尾、翻頁、自動翻頁、繁簡、點擊區域、
/// 音量鍵、朗讀與螢幕設定。和閱讀器內「外觀與排版」面板（精簡版）用同一組區塊與同一個
/// controller 型別，兩處設定的讀寫路徑一致。從閱讀器「外觀與排版 → 更多排版
/// 設定」或下方選單的「進階 → 閱讀偏好」進來時，閱讀器等這一頁關掉才重讀設定。
class ReadingSettingsPage extends StatefulWidget {
  const ReadingSettingsPage({super.key});

  @override
  State<ReadingSettingsPage> createState() => _ReadingSettingsPageState();
}

class _ReadingSettingsPageState extends State<ReadingSettingsPage> {
  final ReaderSettingsController _settings = ReaderSettingsController();
  final UndoNotice _undoNotice = UndoNotice();
  late final ReaderSettingsGroups _groups = ReaderSettingsGroups(
    _settings,
    undoNotice: _undoNotice,
  );
  late final StreamSubscription<String> _saveFailures;

  /// 列數固定的各組，只建一次：別組多一列、少一列時沿用同一份，不跟著重建
  /// （ADR 0037）。帶步進、分段的幾張卡片把控制元件包在各組自己的外框裡，
  /// 清單認不出來：指明帶控制元件，整張卡的列一樣高。
  late final _typography = _groups.typography().withControls();
  late final _fixedMiddle = [
    _groups.pageTurn().withControls(),
    _groups.autoPage(),
    _groups.chineseConvert(),
    _groups.illustrations(),
    _bookDefaults(),
    GroupedSection(
      children: [
        GroupedRow(
          title: '雷點清單',
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const MineWordsPage()),
          ),
        ),
      ],
    ),
    _groups.clickActions(),
  ];
  late final _fixedEnd = [_groups.tts(), _groups.screen().withControls()];

  @override
  void initState() {
    super.initState();
    _saveFailures = _settings.saveFailures.listen(_showMessage);
  }

  void _showMessage(String message) {
    if (!mounted) return;
    AppNotice.of(context).show(message);
  }

  @override
  void dispose() {
    unawaited(_saveFailures.cancel());
    // 「恢復預設」的提示留著的話，「復原」要寫的設定控制器已經釋放了。
    _undoNotice.dismiss();
    // 還沒提交的步進先提交，再釋放控制器。
    _groups.dispose();
    _settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const GlassNavHeader(title: '閱讀偏好'),
      // 一組是清單的一項，進頁時只建畫面上看得到的組；每一列只聽自己的值。
      // 跟著別的設定出現的列（例如「頁尾位置」）有無變了，才重排各組
      // （ADR 0029），而且只重做會增減列的組。
      body: ValueListenableBuilder<Object>(
        valueListenable: _groups.shape,
        builder: (context, _, _) => GroupedListView(
          children: [
            _typography,
            for (final section in _groups.pageLayout()) section.withControls(),
            ..._fixedMiddle,
            if (ReaderDeviceChannel.supportsVolumeKeys) _groups.volumeKey(),
            ..._fixedEnd,
          ],
        ),
      ),
    );
  }

  /// 全部書共用、跟著多台手機同步的偏好。
  Widget _bookDefaults() => GroupedSection(
    children: [
      Selector<SettingsProvider, bool>(
        selector: (_, settings) => settings.hideUnreadChapterTitles,
        builder: (context, value, _) => GroupedSwitchRow(
          title: '隱藏未讀章名',
          value: value,
          onChanged: context
              .read<SettingsProvider>()
              .setHideUnreadChapterTitles,
        ),
      ),
      Selector<SettingsProvider, bool>(
        selector: (_, settings) => settings.replaceEnableDefault,
        builder: (context, value, _) => GroupedSwitchRow(
          title: '新書預設套用替換規則',
          value: value,
          onChanged: context.read<SettingsProvider>().setReplaceEnableDefault,
        ),
      ),
    ],
  );
}
