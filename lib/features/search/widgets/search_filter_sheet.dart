import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:provider/provider.dart';

import '../search_provider.dart';

import 'package:night_reader/shared/widgets/lists/kept_rows.dart';
import 'package:night_reader/shared/widgets/lists/paced_rows.dart';

/// 搜尋結果的篩選面板。
void showSearchFilterSheet(BuildContext context) {
  final provider = context.read<SearchProvider>();
  AppBottomSheet.showCustom<void>(
    context: context,
    isScrollControlled: true,
    // 輸入框控制器由面板擁有，退場動畫結束後才釋放。
    builder: (_) => TextControllersScope(
      initialTexts: [provider.authorFilter, provider.blockedWords],
      builder: (_, fields) => _SearchFilterSheet(
        provider: provider,
        author: fields[0],
        blocked: fields[1],
      ),
    ),
  );
}

class _SearchFilterSheet extends StatefulWidget {
  const _SearchFilterSheet({
    required this.provider,
    required this.author,
    required this.blocked,
  });

  final SearchProvider provider;
  final TextEditingController author;
  final TextEditingController blocked;

  @override
  State<_SearchFilterSheet> createState() => _SearchFilterSheetState();
}

class _SearchFilterSheetState extends State<_SearchFilterSheet> {
  /// 改一個篩選時底下的結果也在同一格換掉；內容沒變的列不跟著重建。
  final KeptRows _rows = KeptRows();

  SearchProvider get _provider => widget.provider;

  void _clear() {
    widget.author.clear();
    _provider.clearResultFilters();
  }

  @override
  Widget build(BuildContext context) => AppBottomSheet(
    title: '篩選搜尋結果',
    trailing: GlassTextButton(label: '清除', onPressed: _clear),
    // 面板在另一條路由上，拿不到頁面的 provider，自己聽它的通知。
    scrollableContent: PacedRows(
      unseen: AppBottomSheet.isOpening,
      // 上面兩組輸入框一定先建，書源列少建一點。
      first: 1,
      builder: (context, pace) => LayoutBuilder(
        builder: (context, constraints) => ListenableBuilder(
          listenable: _provider,
          builder: (context, _) => ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: AppGrouped.sectionGap),
            children: _buildItems(
              (row) => pace.row(
                context,
                row,
                constraints.maxWidth - AppGrouped.margin * 2,
              ),
            ),
          ),
        ),
      ),
    ),
    children: const [],
  );

  /// 搜過的書源可能上百個，一列一項，只建畫面附近的；[paced] 讓一列排隊建。
  List<Widget> _buildItems(Widget Function(Widget row) paced) {
    final sources = _provider.availableSourceFilters;
    final checkedSources = _provider.sourceFilters;
    final onlyInBookshelf = _provider.onlyInBookshelf;
    return [
      // 「只看有封面」「分類包含」拿掉了：封面是書源給不給的事，分類字樣
      // 各書源寫法不一（ADR 0030）。
      _rows.of(
        #conditions,
        onlyInBookshelf,
        () => GroupedSection(
          topGap: 0,
          children: [
            GroupedSwitchRow(
              title: '只看已加入書架',
              value: onlyInBookshelf,
              onChanged: _provider.setOnlyInBookshelf,
            ),
            GroupedTextFieldRow(
              label: '作者包含',
              controller: widget.author,
              hintText: '不限',
              onChanged: _provider.setAuthorFilter,
            ),
          ],
        ),
      ),
      // 屏蔽詞記在手機上、每次搜尋都套用，「清除」不清它：清的是這次搜尋
      // 的篩選。
      _rows.of(
        #blocked,
        0,
        () => GroupedSection(
          children: [
            GroupedTextFieldRow(
              label: '屏蔽詞',
              controller: widget.blocked,
              hintText: '不屏蔽',
              onChanged: _provider.setBlockedWords,
            ),
          ],
        ),
      ),
      if (sources.isEmpty)
        const GroupedSection(
          children: [GroupedRow(title: '目前沒有可篩選的書源', showChevron: false)],
        )
      else ...[
        const SizedBox(height: AppGrouped.sectionGap),
        for (final (index, source) in sources.indexed)
          _sourceRow(
            source,
            paced: paced,
            index: index,
            count: sources.length,
            checked: checkedSources.contains(source),
          ),
      ],
    ];
  }

  Widget _sourceRow(
    String source, {
    required Widget Function(Widget row) paced,
    required int index,
    required int count,
    required bool checked,
  }) => _rows.of(
    source,
    (index, count, checked),
    () => GroupedSliceItem(
      index: index,
      count: count,
      child: paced(
        GroupedCheckRow(
          translate: false,
          exclusive: false,
          title: source,
          selected: checked,
          onTap: () => _provider.toggleSourceFilter(source),
        ),
      ),
    ),
  );
}
