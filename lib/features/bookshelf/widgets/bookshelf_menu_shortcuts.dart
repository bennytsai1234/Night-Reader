import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

typedef _Shortcut = ({GlassMenuItem<Object> item, UiText text, double width});

/// 「整理」子選單下的一排選項。用完整清單的值回傳，保留同一套選取行為。
class BookshelfMenuShortcuts extends StatelessWidget {
  const BookshelfMenuShortcuts({
    super.key,
    required this.choices,
    this.pinFirst = false,
  });

  final List<GlassMenuItem<Object>> choices;

  /// 分組換頁時把「全部」留在左側。
  final bool pinFirst;

  static const _start = AppGlass.menuShortcutInset;
  // 右側圖示的筆畫比圖示框內縮 2。
  static const _end = AppGrouped.rowPadding + 2;
  static const _gap = AppSpacing.sm;
  static const _bottom = 8.0;

  @override
  Widget build(BuildContext context) {
    final ink = Theme.of(context).colorScheme.onSurface;
    final muted = Color.lerp(AppChrome.of(context).sectionText, ink, .15);
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    );
    var height = AppGlass.menuShortcutHeight;
    final measured = <_Shortcut>[];
    for (final item in choices) {
      final selected = item.checked == true;
      final text = UiText(
        item.label,
        translate: item.translate,
        maxLines: 1,
        style: AppTextStyles.bodyBase.copyWith(
          height: 1.25,
          letterSpacing: 0,
          color: selected ? ink : muted,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
        ),
      );
      painter.text = skeletonTextSpan(
        context,
        text: text.displayText(context).data,
        style: text.style,
      );
      painter.layout();
      height = math.max(height, painter.height + _bottom);
      measured.add((item: item, text: text, width: painter.width));
    }
    painter.dispose();

    return SizedBox(
      height: height,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth - _start - _end;
          final pinned =
              pinFirst &&
                  measured.length > 1 &&
                  measured.first.width + _gap * 2 < width
              ? measured.first
              : null;
          final available = width - (pinned?.width ?? 0);
          final pages = <List<_Shortcut>>[];
          var used = 0.0;
          for (final choice in measured.skip(pinned == null ? 0 : 1)) {
            if (pages.isEmpty ||
                pages.last.length == 3 ||
                used + _gap + choice.width > available) {
              pages.add([]);
              used = pinned == null ? 0 : _gap;
            } else {
              used += _gap;
            }
            pages.last.add(choice);
            used += choice.width;
          }

          Widget page(int index) =>
              _row(pages[index], available, pinned != null);
          final selectedPage = pages.indexWhere(
            (page) => page.any((choice) => choice.item.checked == true),
          );
          return Row(
            children: [
              if (pinned != null)
                SizedBox(
                  width: _start + pinned.width + _gap / 2,
                  child: _button(pinned, _start),
                ),
              Expanded(
                child: pages.length == 1
                    ? page(0)
                    : _ShortcutPages(
                        key: ValueKey(selectedPage),
                        initialPage: math.max(0, selectedPage),
                        count: pages.length,
                        buildPage: page,
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  // 各字串之間平分空白，點到空白也能選，只有單一名稱本身過長才拖字。
  Widget _row(List<_Shortcut> page, double available, bool pinned) {
    final total = page.fold(0.0, (sum, choice) => sum + choice.width);
    final gaps = page.length - (pinned ? 0 : 1);
    final gap = gaps == 0 ? 0.0 : math.max(_gap, (available - total) / gaps);
    final children = <Widget>[];
    for (final (index, choice) in page.indexed) {
      final before = index > 0
          ? gap / 2
          : pinned
          ? gap - _gap / 2
          : _start;
      final last = index == page.length - 1;
      final button = _button(choice, before, end: last ? _end : 0);
      children.add(
        last
            ? Expanded(child: button)
            : SizedBox(width: before + choice.width + gap / 2, child: button),
      );
    }
    return Row(children: children);
  }

  Widget _button(_Shortcut choice, double before, {double end = 0}) => Builder(
    builder: (context) => Semantics(
      // 自成一格，讀屏的範圍才是這一顆，不是整排。
      container: true,
      button: true,
      checked: choice.item.checked,
      inMutuallyExclusiveGroup: true,
      child: InkWell(
        onTap: () => Navigator.of(context).pop(choice.item.value),
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start: before,
            end: end,
            bottom: _bottom,
          ),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: DragOverflowText(child: choice.text),
          ),
        ),
      ),
    ),
  );
}

class _ShortcutPages extends StatefulWidget {
  const _ShortcutPages({
    super.key,
    required this.initialPage,
    required this.count,
    required this.buildPage,
  });

  final int initialPage;
  final int count;
  final Widget Function(int) buildPage;

  @override
  State<_ShortcutPages> createState() => _ShortcutPagesState();
}

class _ShortcutPagesState extends State<_ShortcutPages> {
  late final _controller = PageController(initialPage: widget.initialPage);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageView.builder(
    controller: _controller,
    itemCount: widget.count,
    itemBuilder: (_, index) => widget.buildPage(index),
  );
}
