import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/app_scroll_behavior.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

import '../../navigation/still_work.dart';
import '../../theme/app_chrome.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/app_tokens.dart';
import '../popups/app_bottom_sheet.dart';
import '../glass/glass.dart';
import '../hit_slop.dart';
import 'search_field.dart';

/// [GroupFilterBar] 的單一選項：分組值、顯示名稱與其中的書源數。
@immutable
class GroupFilterOption<T> {
  const GroupFilterOption(
    this.value,
    this.label, {
    this.count,
    this.translate = true,
  });

  final T value;
  final String label;
  final int? count;

  /// [label] 是書源的分組名稱時給 false，不跟介面語言轉換（ADR 0066）。
  final bool translate;
}

/// 書源分組篩選列：「全部」固定在最左，其餘分組為可橫向捲動的獨立膠囊，
/// 最右的格狀鈕打開面板一次列出所有分組。
///
/// 為受控元件：點擊已選取的分組不會回報。
///
/// 分組很多時先建放得下的幾顆，其餘在畫面靜止時一格一顆接在右邊
/// （[_LaterChip]，ADR 0037 策略一）；手指碰到這一列、或選了別的分組，還沒
/// 建的當下補齊。
class GroupFilterBar<T> extends StatefulWidget {
  const GroupFilterBar({
    super.key,
    required this.all,
    required this.groups,
    required this.selected,
    required this.onChanged,
  });

  static const double height = GlassCapsule.height;

  /// 「全部」選項，固定不隨捲動移走。
  final GroupFilterOption<T> all;
  final List<GroupFilterOption<T>> groups;
  final T selected;
  final ValueChanged<T> onChanged;

  @override
  State<GroupFilterBar<T>> createState() => _GroupFilterBarState<T>();
}

class _GroupFilterBarState<T> extends State<GroupFilterBar<T>> {
  final Map<T, GlobalKey> _chipKeys = <T, GlobalKey>{};

  /// 還沒輪到的膠囊也現在就建。
  final ValueNotifier<bool> _all = ValueNotifier(false);

  /// 最右的鈕左右一共要補多少。
  static const double _pickerSlop = AppGlass.buttonSize - GlassCapsule.height;

  @override
  void initState() {
    super.initState();
    _revealSelected(animate: false);
  }

  @override
  void dispose() {
    _all.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(GroupFilterBar<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) _revealSelected(animate: true);
  }

  /// 分組還沒讀到時不算：讀到的那一格照樣只建放得下的。
  void _buildAll() {
    if (widget.groups.isNotEmpty) _all.value = true;
  }

  /// 選到捲動區裡的分組時（包括從面板選的），把它捲進可視範圍：它與左邊的
  /// 每一顆都要在，才知道捲到哪裡。
  void _revealSelected({required bool animate}) {
    if (widget.selected != widget.all.value) _buildAll();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chipContext = _chipKeys[widget.selected]?.currentContext;
      if (!mounted || chipContext == null) return;
      Scrollable.ensureVisible(
        chipContext,
        alignment: 0.5,
        duration: animate ? AppMotion.scroll : Duration.zero,
        curve: AppMotion.scrollCurve,
      );
    });
  }

  void _select(T value) {
    if (value == widget.selected) return;
    widget.onChanged(value);
  }

  Future<void> _openPicker() async {
    final picked = await AppBottomSheet.showCustom<_Picked<T>>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _GroupPickerSheet<T>(
        all: widget.all,
        groups: widget.groups,
        selected: widget.selected,
      ),
    );
    if (!mounted || picked == null) return;
    _select(picked.value);
  }

  Widget _chip(GroupFilterOption<T> option, {Key? key}) {
    return GlassCapsule(
      key: key,
      label: option.label,
      translate: option.translate,
      count: option.count,
      selected: option.value == widget.selected,
      onTap: () => _select(option.value),
    );
  }

  /// 寬 [room] 的捲動區看得到的是前幾顆：每一顆的寬度往少的算，寧可多建一兩
  /// 顆，不必先排一次字。
  int _visibleChips(BuildContext context, double room) {
    final em = MediaQuery.textScalerOf(context)
        .scale(AppTextStyles.uiSm.fontSize!);
    var used = 0.0;
    for (final (index, group) in widget.groups.indexed) {
      if (used >= room) return index;
      used += GlassCapsule.horizontalPadding * 2 + AppSpacing.sm;
      for (final char in group.label.characters) {
        final rune = char.runes.first;
        // 半形片假名與半形韓文字母和英數一樣窄。
        final wide = rune >= 0x2e80 && (rune < 0xff61 || rune > 0xffdc);
        used += em * (wide ? 0.9 : 0.25);
      }
    }
    return widget.groups.length;
  }

  @override
  Widget build(BuildContext context) {
    final values = widget.groups.map((group) => group.value).toSet();
    _chipKeys.removeWhere((value, _) => !values.contains(value));

    // 橫向捲動的列照膠囊的高度，才不會把膠囊底部裁掉。
    final height = GlassCapsule.heightOf(context);
    // 膠囊與右邊的鈕 34 高：這一列可點的高度上下補到 44，最右的鈕往左邊的
    // 間隔與右邊的外距補到 44 寬。
    return HitSlop(
      inflate: const EdgeInsets.only(right: _pickerSlop - AppSpacing.sm),
      minSize: const Size(0, AppGlass.buttonSize),
      child: SizedBox(
        height: height,
        child: Row(
          children: [
            _chip(widget.all),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              // 手指一碰到、或用滾輪與讀屏捲動，後面的就要在。
              child: NotificationListener<ScrollUpdateNotification>(
                onNotification: (_) {
                  _buildAll();
                  return false;
                },
                child: Listener(
                  onPointerDown: (_) => _buildAll(),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final visible = _visibleChips(
                        context,
                        constraints.maxWidth,
                      );
                      return SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        physics: const ReleaseFlingPhysics(
                          parent: BouncingScrollPhysics(),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final (index, group) in widget.groups.indexed)
                              _LaterChip(
                                key: ValueKey(group.value),
                                now: index < visible,
                                all: _all,
                                child: Padding(
                                  padding: EdgeInsets.only(
                                    left: index > 0 ? AppSpacing.sm : 0,
                                  ),
                                  child: _chip(
                                    group,
                                    key: _chipKeys.putIfAbsent(
                                      group.value,
                                      GlobalKey.new,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            HitSlop(
              inflate: const EdgeInsets.only(left: AppSpacing.sm),
              child: GlassIconButton(
                icon: Icons.grid_view_rounded,
                tooltip: '全部分組',
                size: height,
                iconSize: 17,
                // 沒有分組時灰掉（ADR 0059）。
                onPressed: widget.groups.isEmpty ? null : _openPicker,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一顆可以晚一點才建的膠囊：[now] 或 [all] 時馬上建，不然等畫面靜止時輪到它，
/// 之前不佔位置。面板上一直有動畫（搜尋的進度）時也只等
/// [AppMotion.latencySettle]。建了就一直在。
class _LaterChip extends StatefulWidget {
  const _LaterChip({
    super.key,
    required this.now,
    required this.all,
    required this.child,
  });

  final bool now;
  final ValueNotifier<bool> all;
  final Widget child;

  @override
  State<_LaterChip> createState() => _LaterChipState();
}

class _LaterChipState extends State<_LaterChip> {
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _ready = widget.now || widget.all.value;
    if (_ready) return;
    widget.all.addListener(_show);
    StillWork.instance.add(_show, atMost: AppMotion.latencySettle);
  }

  @override
  void didUpdateWidget(_LaterChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_ready || !widget.now) return;
    _stopWaiting();
    _ready = true;
  }

  @override
  void dispose() {
    _stopWaiting();
    super.dispose();
  }

  void _stopWaiting() {
    widget.all.removeListener(_show);
    StillWork.instance.remove(_show);
  }

  void _show() {
    _stopWaiting();
    if (mounted) setState(() => _ready = true);
  }

  @override
  Widget build(BuildContext context) =>
      _ready ? widget.child : const SizedBox.shrink();
}

/// 面板的選取結果；包一層才分得出「選了值為 null 的全部」與「直接關閉」。
class _Picked<T> {
  const _Picked(this.value);

  final T value;
}

/// 一次列出所有分組的面板，可用名稱篩選；點選即關閉並套用。
class _GroupPickerSheet<T> extends StatefulWidget {
  const _GroupPickerSheet({
    required this.all,
    required this.groups,
    required this.selected,
  });

  final GroupFilterOption<T> all;
  final List<GroupFilterOption<T>> groups;
  final T selected;

  @override
  State<_GroupPickerSheet<T>> createState() => _GroupPickerSheetState<T>();
}

class _GroupPickerSheetState<T> extends State<_GroupPickerSheet<T>> {
  /// 膠囊 34 高：每一列往上面的間隔補到 44。
  static const double _chipLineGap =
      AppGlass.buttonSize - GroupFilterBar.height;

  final _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Widget _chip(GroupFilterOption<T> option) {
    return HitSlop(
      inflate: const EdgeInsets.only(top: _chipLineGap),
      child: GlassCapsule(
        label: option.label,
        translate: option.translate,
        count: option.count,
        selected: option.value == widget.selected,
        blur: false,
        tint: AppChrome.of(context).groupedSurface,
        onTap: () => Navigator.pop(context, _Picked<T>(option.value)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final query = _query.toLowerCase();
    final matches = query.isEmpty
        ? widget.groups
        : widget.groups
              .where((group) => group.label.toLowerCase().contains(query))
              .toList();

    return AppBottomSheet(
      title: '選擇分組',
      children: [
        SearchField(
          controller: _searchController,
          hintText: '搜尋分組',
          textInputAction: TextInputAction.done,
          onChanged: (value) => setState(() => _query = value.trim()),
        ),
        const SizedBox(height: AppSpacing.lg),
        HitSlop(
          inflate: const EdgeInsets.only(top: _chipLineGap),
          child: Wrap(
            spacing: AppSpacing.sm,
            runSpacing: _chipLineGap,
            children: [
              if (query.isEmpty) _chip(widget.all),
              for (final group in matches) _chip(group),
            ],
          ),
        ),
        if (matches.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: Center(
              child: UiText(
                '找不到符合的分組',
                style: AppTextStyles.bodySm.copyWith(
                  color: AppChrome.of(context).sectionText,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
