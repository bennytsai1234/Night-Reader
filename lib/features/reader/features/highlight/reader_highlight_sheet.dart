import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_sheet.dart';
import 'package:night_reader/features/reader/text_view/overlay/highlight_marks.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/models/reading/excerpt_text.dart';

/// 點正文上已畫的標註打開的面板：畫到的字、換顏色、換底色或底線、備忘、
/// 複製、刪除。換了就存，不另按儲存；備忘在面板收起或切到別的 App 時存。
class ReaderHighlightSheet extends StatefulWidget {
  const ReaderHighlightSheet({
    super.key,
    required this.highlight,
    required this.onChanged,
    required this.onDelete,
  });

  final Highlight highlight;

  /// 換了顏色或樣子：照原本的編號存回去。
  final ValueChanged<Highlight> onChanged;

  /// 按了「刪除」：面板已經收起，提示與復原由呼叫端負責。
  final ValueChanged<Highlight> onDelete;

  @override
  State<ReaderHighlightSheet> createState() => _ReaderHighlightSheetState();
}

class _ReaderHighlightSheetState extends State<ReaderHighlightSheet> {
  late Highlight _highlight = widget.highlight;
  late final TextEditingController _note = TextEditingController(
    text: widget.highlight.note,
  );
  bool _deleted = false;

  /// 切到別的 App 時也存一次：在背景被系統結束時不會走到 [dispose]。
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: _saveNote);
  }

  /// 目前的樣子，備忘照輸入框裡的字。
  Highlight get _current => _highlight.copyWith(note: _note.text.trim());

  void _update(Highlight next) {
    setState(() => _highlight = next);
    widget.onChanged(next);
  }

  /// 備忘改了才存，不是每打一個字存一次。
  void _saveNote() {
    if (_deleted) return;
    final current = _current;
    if (current.note == _highlight.note) return;
    _highlight = current;
    widget.onChanged(current);
  }

  @override
  void dispose() {
    _saveNote();
    _lifecycle.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 面板不會自己避開鍵盤：寫備忘時整個面板墊高鍵盤的高度。
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: ReaderSheetScaffold(
        title: '標註',
        // 看得到面板上方那一段正文，換顏色時就看得到效果。
        maxHeightFactor: 0.7,
        children: [
          GroupedSection(
            children: [
              GroupedRow(
                // 摘錄與章名是書的資料，照閱讀偏好（ADR 0066）。
                translateTitle: false,
                title: context.zh(withSingleLineBreaks(_highlight.quote)),
                maxTitleLines: 4,
                translateSubtitle: false,
                subtitle: context.zh(_highlight.chapterTitle),
                maxSubtitleLines: 1,
              ),
            ],
          ),
          GroupedSection(
            children: [
              HighlightColorRow(
                selected: _highlight.color,
                onSelected: (color) => _update(_current.copyWith(color: color)),
              ),
            ],
          ),
          GroupedSection(
            children: [
              for (final style in HighlightStyle.values)
                GroupedRow(
                  title: style.label,
                  showChevron: false,
                  trailing: style == _highlight.style
                      ? Icon(
                          Icons.check_rounded,
                          color: Theme.of(context).colorScheme.primary,
                        )
                      : null,
                  onTap: () => _update(_current.copyWith(style: style)),
                ),
            ],
          ),
          GroupedSection(
            children: [
              GroupedRow(title: '備忘', showChevron: false),
              GroupedTextFieldRow(
                controller: _note,
                minLines: 2,
                maxLines: 6,
                keyboardType: TextInputType.multiline,
              ),
            ],
          ),
          GroupedSection(
            children: [
              GroupedRow(
                title: '複製',
                showChevron: false,
                onTap: () {
                  unawaited(
                    Clipboard.setData(
                      ClipboardData(
                        text: withSingleLineBreaks(_highlight.quote),
                      ),
                    ),
                  );
                  Navigator.of(context).pop();
                },
              ),
              GroupedRow(
                title: '刪除',
                destructive: true,
                showChevron: false,
                onTap: () {
                  _deleted = true;
                  Navigator.of(context).pop();
                  widget.onDelete(_current);
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 標註的色票：一排圓點，選中的打勾。
class HighlightColorRow extends StatelessWidget implements GroupedSkeletonItem {
  const HighlightColorRow({
    super.key,
    required this.selected,
    required this.onSelected,
  });

  final HighlightColor selected;
  final ValueChanged<HighlightColor> onSelected;

  static const double _swatchSize = 30;

  /// 色票（30）四邊各補到 44 的點擊範圍。
  static const double _swatchSlop = (AppGlass.buttonSize - _swatchSize) / 2;
  static const EdgeInsets _padding = EdgeInsets.symmetric(
    horizontal: AppGrouped.rowPadding,
    vertical: AppSpacing.md,
  );

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final inner = width - _padding.horizontal;
    final count = HighlightColor.values.length;
    final gap = (inner - _swatchSize * count) / (count - 1);
    return GroupedItemShape(
      _swatchSize,
      marks: [
        for (var i = 0; i < count; i++)
          SkeletonShape(
            Rect.fromLTWH(i * (_swatchSize + gap), 0, _swatchSize, _swatchSize),
            radius: AppRadius.pillShape,
          ),
      ],
    ).padded(_padding);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: _padding,
      // 色票上下左右各補到 44 的點擊範圍：色票之間由各自的 [HitSlop] 接，
      // 這一排外面（列的內距裡）的那一截由整排接，[HitSlop] 收不到上層範圍
      // 外的點擊。
      child: HitSlop(
        inflate: const EdgeInsets.all(_swatchSlop),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (final color in HighlightColor.values)
              HitSlop.toMinSize(
                const Size.square(AppGlass.buttonSize),
                child: Semantics(
                  button: true,
                  selected: color == selected,
                  label: context.ui(color.label),
                  excludeSemantics: true,
                  onTap: () => onSelected(color),
                  child: PressScale(
                    onTap: () => onSelected(color),
                    child: Container(
                      width: _swatchSize,
                      height: _swatchSize,
                      decoration: BoxDecoration(
                        color: color.value,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: color == selected
                              ? scheme.primary
                              : scheme.outlineVariant,
                          width: color == selected ? 2.5 : 1,
                        ),
                      ),
                      child: color == selected
                          ? Icon(
                              Icons.check_rounded,
                              size: 18,
                              color: Colors.black.withValues(alpha: 0.7),
                            )
                          : null,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
