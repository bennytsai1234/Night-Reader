import 'package:flutter/material.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

Future<String?> showSourceGroupNameDialog(
  BuildContext context, {
  required String title,
  String? initial,
}) {
  String? inputError;
  return showStatefulAppAlert<String>(
    context: context,
    fieldTexts: [initial ?? ''],
    builder: (dialogContext, setDialogState, fields) {
      void confirm() {
        final name = fields.single.text.trim();
        final error = sourceGroupNameError(name);
        if (error != null) {
          setDialogState(() => inputError = error);
          return;
        }
        Navigator.pop(dialogContext, name);
      }

      return AppAlert<bool>(
        title: title,
        onAction: (confirmed) =>
            confirmed ? confirm() : Navigator.pop(dialogContext),
        content: AlertTextField(
          controller: fields.single,
          autofocus: true,
          errorText: inputError,
          onChanged: (_) {
            if (inputError != null) setDialogState(() => inputError = null);
          },
          onSubmitted: (_) => confirm(),
        ),
        actions: const [
          AppAlertAction(label: '取消', value: false),
          AppAlertAction(label: '確定', value: true, isDefault: true),
        ],
      );
    },
  );
}

Future<Set<String>?> showSourceGroupMemberPicker(
  BuildContext context, {
  required String actionLabel,
  required String group,
  required List<BookSource> sources,
  Set<String> selectedUrls = const <String>{},
}) => Navigator.push<Set<String>>(
  context,
  MaterialPageRoute(
    builder: (_) => SourceGroupMemberPickerPage(
      actionLabel: actionLabel,
      group: group,
      sources: sources,
      selectedUrls: selectedUrls,
    ),
  ),
);

class SourceGroupMemberPickerPage extends StatefulWidget {
  const SourceGroupMemberPickerPage({
    super.key,
    required this.actionLabel,
    required this.group,
    required this.sources,
    this.selectedUrls = const <String>{},
  });

  final String actionLabel;
  final String group;
  final List<BookSource> sources;
  final Set<String> selectedUrls;

  @override
  State<SourceGroupMemberPickerPage> createState() =>
      _SourceGroupMemberPickerPageState();
}

class _SourceGroupMemberPickerPageState
    extends State<SourceGroupMemberPickerPage> {
  final _searchController = TextEditingController();
  late final Set<String> _selected = Set<String>.of(widget.selectedUrls);
  String _query = '';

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
    final padding = MediaQuery.paddingOf(context);

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassNavHeader(
        titleWidget: KeyedSubtree(
          key: ValueKey('${widget.actionLabel}:${widget.group}'),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: context.ui(widget.actionLabel)),
                TextSpan(text: '「${widget.group}」'),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.titleSm.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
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
        bottomHeight: SearchField.height,
      ),
      body: Builder(
        builder: (bodyContext) {
          final bodyPadding = MediaQuery.paddingOf(bodyContext);
          return ListView.builder(
            padding:
                EdgeInsets.only(
                  top: bodyPadding.top,
                  bottom: padding.bottom + AppGrouped.sectionGap,
                ) +
                ReadableWidth.insetOf(context),
            itemCount: sources.length,
            itemBuilder: (context, index) {
              final source = sources[index];
              final url = source.bookSourceUrl;
              return GroupedSliceItem(
                index: index,
                count: sources.length,
                child: GroupedCheckRow(
                  translate: false,
                  title: source.bookSourceName,
                  subtitle: url,
                  selected: _selected.contains(url),
                  onTap: () => setState(() {
                    if (!_selected.remove(url)) _selected.add(url);
                  }),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
