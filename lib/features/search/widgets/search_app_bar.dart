import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/book/book_kind_mark.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:provider/provider.dart';

import '../search_provider.dart';

/// 搜尋條件選單裡，類別以外的兩項。
enum _SearchOption { scope, precise }

/// 搜尋框看得到的狀態；只有這些值變了才重建，搜尋進度與結果批次不會順便
/// 更新它。各類別的書源數打開選單時才讀。
typedef _FieldState = ({
  BookSourceKind kind,
  String scope,
  bool precision,
  bool unfinished,
});

/// 搜尋頁首，一行：返回、搜尋框、✦（AI 找書，ADR 0060）。
///
/// 要搜哪一類書、搜尋範圍與精準搜尋收在搜尋框右端的一顆小膠囊裡。搜尋由鍵盤的
/// 搜尋鍵送出；搜尋中，清除鈕的位置換成「結束」。
///
/// 跟著 [provider] 變的只有搜尋框（[_FieldState]），左右兩顆鈕不重建。
class SearchAppBar extends StatelessWidget implements PreferredSizeWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final SearchProvider provider;
  final ValueChanged<String> onSearch;
  final VoidCallback? onScopePressed;
  final VoidCallback onBack;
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
  });

  @override
  Size get preferredSize => const GlassNavHeader().preferredSize;

  static _FieldState _fieldStateOf(SearchProvider provider) => (
    kind: provider.kind,
    scope: provider.searchScope.toString(),
    precision: provider.precisionSearch,
    unfinished: provider.stage.unfinished,
  );

  @override
  Widget build(BuildContext context) {
    return GlassNavHeader(
      leading: GlassIconButton(
        icon: Icons.arrow_back_ios_new_rounded,
        iconSize: 20,
        tooltip: '返回',
        onPressed: onBack,
      ),
      search: Selector<SearchProvider, _FieldState>(
        selector: (_, provider) => _fieldStateOf(provider),
        builder: (context, _, _) => SearchField(
          controller: controller,
          focusNode: focusNode,
          hintText: '搜尋書名或作者',
          // 窄手機上讓位給寫著類別的小膠囊，沒打字時膠囊才不會只剩圖示。
          shortHintText: '書名或作者',
          onSubmitted: onSearch,
          // 放到背景後暫停中的也還沒搜完：照樣是「結束」（ADR 0070）。
          onStop: provider.stage.unfinished ? provider.stopSearch : null,
          capsule: SearchFieldCapsule(
            widthOf: (context) => _FilterCapsule.widthOf(context, provider),
            builder: (context, {required compact}) => _FilterCapsule(
              provider: provider,
              onScopePressed: onScopePressed,
              compact: compact,
            ),
          ),
        ),
      ),
      actions: [
        GlassIconButton(
          icon: Icons.auto_awesome_outlined,
          tooltip: 'AI 找書',
          color: Theme.of(context).colorScheme.primary,
          onPressed: onAiFind,
        ),
      ],
    );
  }
}

/// 搜尋框右端的小膠囊：寫目前的類別，點了開類別、範圍、精準的選單。範圍不是
/// 全部、或精準開著時用選中色。
class _FilterCapsule extends StatelessWidget {
  const _FilterCapsule({
    required this.provider,
    required this.onScopePressed,
    required this.compact,
  });

  final SearchProvider provider;
  final VoidCallback? onScopePressed;
  final bool compact;

  /// 膠囊上的字，兩個字。
  static String _shortLabel(BookSourceKind kind) => switch (kind) {
    BookSourceKind.comic => '漫畫',
    BookSourceKind.audio => '有聲',
    _ => '小說',
  };

  static bool _filtered(SearchProvider provider) =>
      !provider.searchScope.isAll || provider.precisionSearch;

  /// 系統字級大到膠囊比 [GlassCapsule.height] 高時，整顆等比例縮回那個高度。
  static double widthOf(BuildContext context, SearchProvider provider) =>
      GlassCapsule.widthOf(
        context,
        _shortLabel(provider.kind),
        selected: _filtered(provider),
        trailingIcon: true,
      ) *
      GlassCapsule.height /
      GlassCapsule.heightOf(context);

  /// 類別同發現頁的書源類型：書源數、勾選目前那一類、右側圖示；沒有書源的
  /// 那一類灰掉（ADR 0059）。
  Future<void> _open(BuildContext capsuleContext) async {
    // 選單關掉後鍵盤不再跳出來。
    FocusManager.instance.primaryFocus?.unfocus();
    final scope = provider.searchScope;
    final scopeName = scope.isAll ? capsuleContext.ui('全部') : scope.display;
    final picked = await showGlassMenu<Object>(
      context: capsuleContext,
      // 從整個搜尋框往下開：和其他頁首選單一樣離一段，右緣切齊框邊。
      anchor: globalRectOf(capsuleContext)
          .inflate((AppGlass.buttonSize - GlassCapsule.height) / 2),
      entries: [
        for (final option in SearchProvider.switchableKinds)
          GlassMenuItem(
            value: option,
            label: '${option.sourceLabel}　${provider.kindCounts[option] ?? 0}',
            icon: BookKindMark.switchIconOf(option),
            checked: option == provider.kind,
            enabled: provider.kindCounts.containsKey(option),
          ),
        const GlassMenuDivider(),
        GlassMenuItem(
          value: _SearchOption.scope,
          label: '${capsuleContext.ui('搜尋範圍')}　$scopeName',
          // 書源的分組或名稱照原文（ADR 0066）。
          translate: false,
          icon: Icons.layers_outlined,
          enabled: onScopePressed != null,
        ),
        const GlassMenuDivider(),
        GlassMenuItem(
          value: _SearchOption.precise,
          label: '精準搜尋',
          icon: Icons.text_fields_rounded,
          checked: provider.precisionSearch,
          toggle: true,
        ),
      ],
    );
    switch (picked) {
      case final BookSourceKind kind:
        provider.setKind(kind);
      case _SearchOption.scope:
        onScopePressed?.call();
      case _SearchOption.precise:
        unawaited(provider.togglePrecisionSearch());
    }
  }

  @override
  Widget build(BuildContext context) {
    final kind = provider.kind;
    final scope = provider.searchScope;
    final filtered = _filtered(provider);
    final label = _shortLabel(kind);
    return SizedBox(
      height: GlassCapsule.height,
      child: Builder(
        builder: (capsuleContext) => FittedBox(
          fit: BoxFit.scaleDown,
          child: GlassMorph(
            blur: false,
            alignment: Alignment.centerRight,
            tint: filtered
                ? GlassCapsule.selectedTintOf(
                    Theme.of(context).colorScheme,
                    opacity: 1,
                  )
                : AppChrome.of(context).glassTint,
            child: GlassCapsule(
              key: ValueKey((label, compact, filtered)),
              label: label,
              icon: compact ? BookKindMark.switchIconOf(kind) : null,
              iconOnly: compact,
              trailingIcon: compact ? null : Icons.expand_more_rounded,
              selected: filtered,
              tooltip: [
                '搜尋的類別：${kind.sourceLabel}',
                if (!scope.isAll) '範圍：${scope.display}',
                if (provider.precisionSearch) '精準搜尋',
              ].join('，'),
              onTap: () => _open(capsuleContext),
            ),
          ),
        ),
      ),
    );
  }
}
