import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:provider/provider.dart';

import 'settings_provider.dart';

class MineWordsPage extends StatefulWidget {
  const MineWordsPage({super.key});

  @override
  State<MineWordsPage> createState() => _MineWordsPageState();
}

class _MineWordsPageState extends State<MineWordsPage> {
  final _undo = UndoNotice();

  Future<void> _edit([String? original]) async {
    final settings = context.read<SettingsProvider>();
    final typed = await showAppPrompt(
      context: context,
      title: original == null ? '新增雷點' : '修改雷點',
      initialText: original ?? '',
      allowEmpty: original != null,
      errorOf: (text) =>
          settings.hasMineWord(text, except: original) ? '已在雷點清單中' : null,
    );
    if (typed == null || !mounted || typed == original) return;
    await _save(typed, original);
  }

  Future<void> _save(String word, String? original) async {
    final settings = context.read<SettingsProvider>();
    final index = original == null ? -1 : settings.mineWords.indexOf(original);
    try {
      final changed = await settings.changeMineWord(word, original: original);
      if (!changed || !mounted || original == null || word.isNotEmpty) return;
      _undo.show(
        context,
        message: (count) => count == 1 ? '已刪除雷點' : '已刪除 $count 項雷點',
        undo: () async {
          await settings.changeMineWord(original, position: index);
        },
      );
    } catch (_) {
      if (mounted) AppNotice.of(context).show('雷點清單儲存失敗');
    }
  }

  @override
  Widget build(BuildContext context) {
    final words = context.select((SettingsProvider s) => s.mineWords);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const GlassNavHeader(title: '雷點清單'),
      body: SwipeActionsGroup(
        child: GroupedListView(
          children: [
            GroupedSection(
              sliced: true,
              children: [
                for (final word in words)
                  SwipeActions(
                    key: ValueKey(word),
                    trailing: [
                      SwipeAction(
                        label: '刪除',
                        icon: Icons.delete_outline_rounded,
                        color: AppTint.rust.color,
                        destructive: true,
                        onPressed: () => unawaited(_save('', word)),
                      ),
                    ],
                    child: _WordRow(
                      title: word,
                      onTap: () => unawaited(_edit(word)),
                    ),
                  ),
                GroupedRow(
                  title: '新增',
                  accent: true,
                  showChevron: false,
                  onTap: () => unawaited(_edit()),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 讓滑動時的刪除按鈕藏在不透明的列下方，進場骨架沿用同一列。
class _WordRow extends GroupedRow {
  const _WordRow({required super.title, required super.onTap})
    : super(translateTitle: false, showChevron: false);

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: AppChrome.of(context).groupedSurface,
    child: super.build(context),
  );
}
