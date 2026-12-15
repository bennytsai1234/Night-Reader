import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_haptics.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/context_ext.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';

import '../source_manager_provider.dart';

import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';

/// 書源管理底部的浮動玻璃工具列（有書源時一直在）— 對標 legado SelectActionBar。
/// 提供反選、刪除與其餘批次操作選單；全選放在導航頁首。
class SelectActionBar extends StatelessWidget {
  final SourceManagerProvider provider;

  // 溢出選單回呼
  final VoidCallback onEnable;
  final VoidCallback onDisable;
  final VoidCallback onAddGroup;
  final VoidCallback onRemoveGroup;
  final VoidCallback onEnableExplore;
  final VoidCallback onDisableExplore;
  final VoidCallback onSelectInterval;
  final VoidCallback onMoveToTop;
  final VoidCallback onMoveToBottom;
  final VoidCallback onExport;
  final VoidCallback onShare;
  final VoidCallback onCheckSource;
  final VoidCallback onAiRepair;
  final VoidCallback onClearCheckMarks;
  final VoidCallback onDelete;
  final bool externallyBusy;

  const SelectActionBar({
    super.key,
    required this.provider,
    required this.onEnable,
    required this.onDisable,
    required this.onAddGroup,
    required this.onRemoveGroup,
    required this.onEnableExplore,
    required this.onDisableExplore,
    required this.onSelectInterval,
    required this.onMoveToTop,
    required this.onMoveToBottom,
    required this.onExport,
    required this.onShare,
    required this.onCheckSource,
    required this.onAiRepair,
    required this.onClearCheckMarks,
    required this.onDelete,
    this.externallyBusy = false,
  });

  /// 工具列本體高度（不含系統區與上下間距）。
  static const double height = AppGlass.buttonSize + AppSpacing.sm * 2;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chrome = AppChrome.of(context);
    final selectCount = provider.selectedSourceCount;
    final allCount = provider.sources.length;
    final visibleSelectedCount = provider.sources
        .where((source) => provider.isSourceSelected(source.bookSourceUrl))
        .length;
    final hiddenSelectedCount = selectCount - visibleSelectedCount;
    final hasSelection = selectCount > 0;
    final isBusy = provider.isMutationBusy || externallyBusy;
    final actionsEnabled = hasSelection && !isBusy;
    final selectionLabel = allCount == 0 && hasSelection
        ? '已選 $selectCount 個（目前篩選無項目）'
        : '$visibleSelectedCount/$allCount'
              '${hiddenSelectedCount > 0 ? '，另選 $hiddenSelectedCount 個' : ''}';

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: AppGlass.tabBarBottomGap),
      child: Padding(
        // 和書源清單的卡片左右切齊（平板上收在內容欄裡）。
        padding: ReadableWidth.cardInsetOf(context),
        child: FloatingGlassToolbar(
          height: height,
          child: Row(
            children: [
              _BarTextButton(
                label: hasSelection ? '反選' : '全選',
                color: scheme.onSurface,
                onTap: allCount > 0 && !isBusy
                    ? () {
                        AppHaptics.select();
                        if (hasSelection) {
                          provider.revertSelection();
                        } else {
                          provider.selectAll();
                        }
                      }
                    : null,
              ),
              Expanded(
                child: DragOverflowText(
                  child: UiText(
                    selectionLabel,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    style: AppTextStyles.uiSm.copyWith(
                      color: chrome.sectionText,
                    ),
                  ),
                ),
              ),
              _BarTextButton(
                label: '刪除',
                color: context.danger,
                onTap: actionsEnabled ? onDelete : null,
              ),
              Builder(
                builder: (buttonContext) => GlassMenuButton<String>(
                  enabled: actionsEnabled,
                  tooltip: isBusy ? '操作進行中' : '更多批次操作',
                  entriesBuilder: (_) => _entries(selectCount),
                  onSelected: (value) => _onMenuSelected(buttonContext, value),
                  child: SizedBox.square(
                    dimension: AppGlass.buttonSize,
                    child: Icon(
                      Icons.more_horiz_rounded,
                      size: 22,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 第一層：會展開的四項右邊是「›」（同書源管理「更多」）；連續選取、
  /// 置頂、置底直接做。連續選取要選了兩個以上才有範圍。
  static List<GlassMenuEntry<String>> _entries(int selectCount) => [
    const GlassMenuItem(value: 'menu_toggle', label: '啟用與停用', submenu: true),
    const GlassMenuItem(value: 'menu_group', label: '分組', submenu: true),
    const GlassMenuDivider(),
    GlassMenuItem(
      value: 'select_interval',
      icon: Icons.select_all,
      label: '連續選取',
      enabled: selectCount >= 2,
    ),
    const GlassMenuItem(
      value: 'top',
      icon: Icons.vertical_align_top,
      label: '置頂',
    ),
    const GlassMenuItem(
      value: 'bottom',
      icon: Icons.vertical_align_bottom,
      label: '置底',
    ),
    const GlassMenuDivider(),
    const GlassMenuItem(value: 'menu_share', label: '匯出與分享', submenu: true),
    const GlassMenuItem(value: 'menu_check', label: '校驗與修復', submenu: true),
  ];

  /// 第二層；校驗與 AI 修復在有背景工作跑的時候是灰的：一次一件（ADR 0058）。
  static Map<String, List<GlassMenuEntry<String>>> _submenus() => {
    'menu_toggle': [
      GlassMenuItem(
        value: 'enable',
        icon: Icons.toggle_on_outlined,
        label: '啟用選中',
      ),
      GlassMenuItem(
        value: 'disable',
        icon: Icons.toggle_off_outlined,
        label: '停用選中',
      ),
      GlassMenuDivider(),
      GlassMenuItem(
        value: 'enable_explore',
        icon: Icons.travel_explore,
        label: '啟用發現',
      ),
      GlassMenuItem(
        value: 'disable_explore',
        icon: Icons.explore_off_outlined,
        label: '停用發現',
      ),
    ],
    'menu_group': [
      GlassMenuItem(
        value: 'add_group',
        icon: Icons.playlist_add,
        label: '加入分組',
      ),
      GlassMenuItem(
        value: 'remove_group',
        icon: Icons.playlist_remove,
        label: '移出分組',
      ),
    ],
    'menu_share': [
      GlassMenuItem(
        value: 'export',
        icon: Icons.file_download_outlined,
        label: '匯出選中',
      ),
      GlassMenuItem(value: 'share', icon: Icons.share_outlined, label: '分享選中'),
    ],
    'menu_check': [
      GlassMenuItem(
        value: 'check',
        enabled: backgroundWorkIdle(),
        icon: Icons.playlist_add_check,
        label: '校驗選中',
      ),
      GlassMenuItem(
        value: 'ai_repair',
        enabled: backgroundWorkIdle(),
        icon: Icons.auto_fix_high_outlined,
        label: 'AI 修復選中',
      ),
      GlassMenuItem(
        value: 'clear_check_marks',
        icon: Icons.layers_clear_outlined,
        label: '清除校驗標記',
      ),
    ],
  };

  Future<void> _onMenuSelected(BuildContext buttonContext, String value) async {
    if (_submenus()[value] case final entries?) {
      final picked = await showGlassSubmenu<String>(buttonContext, entries);
      if (picked != null) _runAction(picked);
      return;
    }
    _runAction(value);
  }

  void _runAction(String value) {
    switch (value) {
      case 'enable':
        onEnable();
      case 'disable':
        onDisable();
      case 'add_group':
        onAddGroup();
      case 'remove_group':
        onRemoveGroup();
      case 'enable_explore':
        onEnableExplore();
      case 'disable_explore':
        onDisableExplore();
      case 'select_interval':
        onSelectInterval();
      case 'top':
        onMoveToTop();
      case 'bottom':
        onMoveToBottom();
      case 'export':
        onExport();
      case 'share':
        onShare();
      case 'check':
        onCheckSource();
      case 'ai_repair':
        onAiRepair();
      case 'clear_check_marks':
        onClearCheckMarks();
    }
  }
}

class _BarTextButton extends StatelessWidget {
  const _BarTextButton({
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      child: PressScale(
        onTap: onTap,
        child: SizedBox(
          height: AppGlass.buttonSize,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: Center(
              widthFactor: 1,
              child: UiText(
                label,
                style: AppTextStyles.uiMd.copyWith(
                  color: context.actionColor(color, enabled: enabled),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
