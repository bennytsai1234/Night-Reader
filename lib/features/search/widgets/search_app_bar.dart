import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/shared/widgets/book/book_kind_mark.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

import 'package:provider/provider.dart';

import '../search_provider.dart';

import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/text/filled_text_builder.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// 膠囊那一排看得到的狀態；只有這些值變了才重建，搜尋進度與結果批次不會
/// 順便更新它。
typedef _CapsuleState = ({
  BookSourceKind kind,
  List<BookSourceKind> kinds,
  Map<BookSourceKind, int> kindCounts,
  String scope,
  bool precision,
  bool unfinished,
});

/// SearchAppBar - 搜尋頁面頂部欄
/// (對標 Legado SearchActivity 的 TitleBar + SearchView)
///
/// Telegram 式搜尋頁首：上排是返回、圓角搜尋框與 ✦（AI 找書），下排是玻璃膠囊，
/// 字都是兩個字：
/// - 搜哪一類書（書源不只一類時才有）
/// - 搜尋範圍（點擊觸發 onScopePressed）
/// - 精準搜尋切換
/// - 開始／停止搜尋
///
/// 跟著 [provider] 變的只有膠囊那一排（[_CapsuleState]），搜尋框與左右兩顆鈕
/// 不重建。
class SearchAppBar extends StatelessWidget implements PreferredSizeWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final SearchProvider provider;
  final ValueChanged<String> onSearch;
  final VoidCallback? onScopePressed;
  final VoidCallback onBack;

  /// 搜尋框右邊的 ✦：AI 找書（ADR 0060）。
  final VoidCallback onAiFind;

  const SearchAppBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.provider,
    required this.onSearch,
    required this.onBack,
    required this.onAiFind,
    this.onScopePressed,
    required this.capsuleHeight,
  });

  /// 膠囊那一列多高（[GlassCapsule.heightOf]）：頁首的高度在排版前就要知道，
  /// 由放頁首的頁面量好給。
  final double capsuleHeight;

  @override
  Size get preferredSize =>
      GlassNavHeader(bottomHeight: capsuleHeight).preferredSize;

  /// 類別膠囊上的字，兩個字。
  static String _shortLabel(BookSourceKind kind) => switch (kind) {
    BookSourceKind.comic => '漫畫',
    BookSourceKind.audio => '有聲',
    _ => '小說',
  };

  /// 類別選單同發現頁的書源類型：書源數、勾選目前那一類、右側圖示；
  /// 沒有書源的那一類灰掉（ADR 0059）。
  Future<void> _pickKind(BuildContext capsuleContext) async {
    final current = provider.kind;
    final picked = await showGlassMenu<BookSourceKind>(
      context: capsuleContext,
      anchor: globalRectOf(capsuleContext),
      entries: [
        for (final option in SearchProvider.switchableKinds)
          GlassMenuItem(
            value: option,
            label: '${option.sourceLabel}　${provider.kindCounts[option] ?? 0}',
            icon: BookKindMark.switchIconOf(option),
            checked: option == current,
            enabled: provider.kindCounts.containsKey(option),
          ),
      ],
    );
    if (picked != null) provider.setKind(picked);
  }

  @override
  Widget build(BuildContext context) {
    return GlassNavHeader(
      automaticallyImplyLeading: false,
      titleWidget: Padding(
        // NavigationToolbar 兩側已有 middleSpacing，補到與分組卡片對齊；
        // 平板上跟著內容欄（[ReadableWidth]）。
        padding: EdgeInsets.symmetric(
          horizontal: ReadableWidth.sideOf(MediaQuery.sizeOf(context).width),
        ),
        // 左右各一顆：只有圖示、和搜尋框同高，
        // 搜尋框在標題的位置。兩顆鈕的 44 寬把圖示到搜尋框的間隔與圖示外側
        // 到卡片邊的內距算在裡面，圖示的位置不變。
        child: Row(
          children: [
            _BareAction(
              icon: Icons.arrow_back_ios_new_rounded,
              iconSize: 20,
              tooltip: '返回',
              onPressed: onBack,
              outerSide: _BareActionSide.start,
            ),
            Expanded(
              child: SearchField(
                controller: controller,
                focusNode: focusNode,
                hintText: '搜尋書名或作者',
                onSubmitted: onSearch,
              ),
            ),
            _BareAction(
              icon: Icons.auto_awesome_outlined,
              iconSize: 24,
              tooltip: 'AI 找書',
              accent: true,
              onPressed: onAiFind,
              outerSide: _BareActionSide.end,
            ),
          ],
        ),
      ),
      bottomHeight: capsuleHeight,
      bottom: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
        child: Selector<SearchProvider, _CapsuleState>(
          selector: (_, provider) => _capsuleStateOf(provider),
          shouldRebuild: (before, after) => !_sameCapsules(before, after),
          builder: (context, _, _) => _buildCapsules(context),
        ),
      ),
    );
  }

  static _CapsuleState _capsuleStateOf(SearchProvider provider) => (
    kind: provider.kind,
    kinds: provider.kinds,
    kindCounts: provider.kindCounts,
    scope: provider.searchScope.toString(),
    precision: provider.precisionSearch,
    unfinished: provider.stage.unfinished,
  );

  static bool _sameCapsules(_CapsuleState before, _CapsuleState after) =>
      before.kind == after.kind &&
      listEquals(before.kinds, after.kinds) &&
      mapEquals(before.kindCounts, after.kindCounts) &&
      before.scope == after.scope &&
      before.precision == after.precision &&
      before.unfinished == after.unfinished;

  /// 類別、範圍、精準與「搜尋」一排。
  ///
  /// 範圍膠囊是唯一能縮的，放得下就照原寬（不和右側留白平分空間）；範圍名稱
  /// 放不下時收到最後一個完整的字，其餘拖動看。系統字級大到連一個字都放不下
  /// 時不再縮它，四顆排好整排等比例縮到剛好放得下，每一顆都看得到、按得到。
  Widget _buildCapsules(BuildContext context) {
    final scope = provider.searchScope;
    final kind = provider.kind;
    final kindLabel = _shortLabel(kind);
    final kindSelected =
        provider.kinds.isNotEmpty && kind != provider.kinds.first;
    const preciseLabel = '精準';
    // 放到背景後暫停中的也還沒搜完：照樣是「結束」（ADR 0070）。
    final unfinished = provider.stage.unfinished;
    final actionLabel = unfinished ? '結束' : '搜尋';
    final kindCapsule = Builder(
      builder: (capsuleContext) => GlassCapsule(
        label: kindLabel,
        icon: BookKindMark.switchIconOf(kind),
        trailingIcon: Icons.expand_more_rounded,
        selected: kindSelected,
        tooltip: '搜尋的類別：${kind.sourceLabel}',
        // 三類都沒有書源時整顆停用（ADR 0059）。
        onTap: provider.kindCounts.isEmpty
            ? null
            : () => _pickKind(capsuleContext),
      ),
    );
    final scopeCapsule = GlassCapsule(
      label: scope.isAll ? '全部' : scope.display,
      // 書源的分組或名稱照原文（ADR 0066）。
      translate: scope.isAll,
      icon: Icons.layers_outlined,
      trailingIcon: Icons.expand_more_rounded,
      selected: !scope.isAll,
      tooltip: '選擇搜尋範圍：${scope.display}',
      onTap: onScopePressed,
    );
    final preciseCapsule = GlassCapsule(
      label: preciseLabel,
      icon: provider.precisionSearch
          ? Icons.check_rounded
          : Icons.text_fields_rounded,
      selected: provider.precisionSearch,
      tooltip: '精準搜尋',
      onTap: provider.togglePrecisionSearch,
    );
    // 搜尋框沒有字時「搜尋」灰著；搜尋中的「結束」不看框裡的字。
    final actionCapsule = FilledTextBuilder(
      controller: controller,
      builder: (context, filled) => GlassCapsule(
        label: actionLabel,
        icon: unfinished ? Icons.stop_rounded : Icons.search_rounded,
        foregroundColor: unfinished
            ? Theme.of(context).colorScheme.error
            : null,
        tooltip: unfinished ? '結束搜尋' : '搜尋',
        onTap: unfinished
            ? provider.stopSearch
            : filled
            ? () => onSearch(controller.text)
            : null,
      ),
    );
    const gap = SizedBox(width: AppSpacing.sm);
    double scopeWidth(String label) => GlassCapsule.widthOf(
      context,
      label,
      selected: !scope.isAll,
      icon: true,
      trailingIcon: true,
    );
    return LayoutBuilder(
      builder: (context, box) {
        final scopeRoom =
            box.maxWidth -
            GlassCapsule.widthOf(
              context,
              kindLabel,
              selected: kindSelected,
              icon: true,
              trailingIcon: true,
            ) -
            GlassCapsule.widthOf(
              context,
              preciseLabel,
              selected: provider.precisionSearch,
              icon: true,
            ) -
            GlassCapsule.widthOf(context, actionLabel, icon: true) -
            AppSpacing.sm * 3;
        if (scopeRoom >= scopeWidth('全')) {
          return Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    kindCapsule,
                    gap,
                    Flexible(child: scopeCapsule),
                    gap,
                    preciseCapsule,
                  ],
                ),
              ),
              gap,
              actionCapsule,
            ],
          );
        }
        return FittedBox(
          fit: BoxFit.scaleDown,
          // 縮過之後比這一列矮，上下空出來的也算點到膠囊。
          child: HitSlop(
            inflate: const EdgeInsets.symmetric(
              vertical: AppGlass.buttonSize / 2,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                kindCapsule,
                gap,
                // 分組、書源的名稱再長也只佔兩個字寬，不把整排縮得更小。
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: scopeWidth('全部') + 1),
                  child: scopeCapsule,
                ),
                gap,
                preciseCapsule,
                gap,
                actionCapsule,
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 鈕靠螢幕邊的那一側。
enum _BareActionSide { start, end }

/// 搜尋頁首兩側的鈕：只有圖示、不加底，和搜尋框同寬高的一格
/// ✦ 是 24 的強調色，有沒有設定 AI 服務都在。
///
/// 點擊範圍 44×44：圖示外側到卡片邊的內距（[AppGrouped.margin] −
/// [AppSpacing.md]）與圖示到搜尋框的間隔（[AppSpacing.md]）都算在鈕裡，圖示
/// 離螢幕邊與搜尋框的距離沒變。
class _BareAction extends StatelessWidget {
  const _BareAction({
    required this.icon,
    required this.iconSize,
    required this.tooltip,
    required this.onPressed,
    required this.outerSide,
    this.accent = false,
  });

  final IconData icon;
  final double iconSize;
  final String tooltip;
  final VoidCallback onPressed;
  final _BareActionSide outerSide;
  final bool accent;

  /// 圖示所在的那一格的寬度。
  static const double _iconCell = 28;
  static const double _outer = AppGrouped.margin - AppSpacing.md;
  static const double _inner = AppSpacing.md;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final start = outerSide == _BareActionSide.start;
    return Tooltip(
      message: context.ui(tooltip),
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: context.ui(tooltip),
        child: PressScale(
          scale: 0.9,
          onTap: onPressed,
          child: SizedBox(
            width: _outer + _iconCell + _inner,
            height: AppGlass.buttonSize,
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                start: start ? _outer : _inner,
                end: start ? _inner : _outer,
              ),
              child: Center(
                child: Icon(
                  icon,
                  size: iconSize,
                  color: accent ? scheme.primary : scheme.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
