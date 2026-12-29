import 'package:flutter/material.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

Future<String?> showSourceGroupNameDialog(
  BuildContext context, {
  required String title,
  String? initial,
}) => showAppPrompt(
  context: context,
  title: title,
  initialText: initial ?? '',
  errorOf: sourceGroupNameError,
);

Future<Set<String>?> showSourceGroupMemberPicker(
  BuildContext context, {
  required String actionLabel,
  required String group,
  required List<BookSource> sources,
  Set<String> selectedUrls = const <String>{},
}) => Navigator.push<Set<String>>(
  context,
  MaterialPageRoute(
    builder: (_) => _SourceGroupMemberPickerPage(
      actionLabel: actionLabel,
      group: group,
      sources: sources,
      selectedUrls: selectedUrls,
    ),
  ),
);

class _SourceGroupMemberPickerPage extends StatefulWidget {
  const _SourceGroupMemberPickerPage({
    required this.actionLabel,
    required this.group,
    required this.sources,
    required this.selectedUrls,
  });

  final String actionLabel;
  final String group;
  final List<BookSource> sources;
  final Set<String> selectedUrls;

  @override
  State<_SourceGroupMemberPickerPage> createState() =>
      _SourceGroupMemberPickerPageState();
}

class _SourceGroupMemberPickerPageState
    extends State<_SourceGroupMemberPickerPage> {
  final _searchController = TextEditingController();
  late final Set<String> _selected = Set<String>.of(widget.selectedUrls);
  String _query = '';

  /// 每個書源上次建好的那一列；勾一個時只有那一列不同，其餘的不重建。
  final Map<String, (bool, Widget)> _rows = {};

  Widget _row(BookSource source) {
    final url = source.bookSourceUrl;
    final selected = _selected.contains(url);
    final last = _rows[url];
    if (last != null && last.$1 == selected) return last.$2;
    final row = GroupedCheckRow(
      translate: false,
      title: source.bookSourceName,
      subtitle: url,
      selected: selected,
      onTap: () => setState(() {
        if (!_selected.remove(url)) _selected.add(url);
      }),
    );
    _rows[url] = (selected, row);
    return row;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _query.toLowerCase();
    final sources = query.isEmpty
        ? widget.sources
        : widget.sources
              .where(
                (source) =>
                    source.bookSourceName.toLowerCase().contains(query) ||
                    source.bookSourceUrl.toLowerCase().contains(query),
              )
              .toList();

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassNavHeader(
        titleWidget: NavHeaderTitle(
          '${context.ui(widget.actionLabel)}「${widget.group}」',
          translate: false,
        ),
        actions: [
          GlassTextButton(
            label: _selected.isEmpty ? '完成' : '完成（${_selected.length}）',
            emphasized: true,
            onPressed: _selected.isEmpty
                ? null
                : () => Navigator.pop(context, Set<String>.of(_selected)),
          ),
        ],
        bottom: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
          child: SearchField(
            controller: _searchController,
            hintText: '搜尋書源名稱、網址',
            glass: true,
            onChanged: (value) => setState(() => _query = value.trim()),
          ),
        ),
        bottomHeight: SearchField.heightOf(context),
      ),
      body: GroupedListView(
        children: [
          if (sources.isNotEmpty)
            GroupedSection(
              sliced: true,
              children: [for (final source in sources) _row(source)],
            ),
        ],
      ),
    );
  }
}
