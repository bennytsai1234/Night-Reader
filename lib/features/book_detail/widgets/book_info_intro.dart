import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/core/models/book/book_reading_state.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/utils/string_utils.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_shapes.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';

import 'book_info_header.dart';

/// 書源有問題時資訊上方的一列：寫哪裡不能讀，要登入才讀得到時點了去登入
/// （ADR 0038）。
class BookSourceIssue extends StatelessWidget implements GroupedSkeletonItem {
  const BookSourceIssue({super.key, required this.message, this.action});

  final String message;

  /// 按這一列能做的事：登入書源，或打開占用同一網址的那本書。
  final ({String label, VoidCallback onTap})? action;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedItemShape.of(build(context), context: context, width: width);

  @override
  Widget build(BuildContext context) => GroupedSection(
    children: [
      GroupedRow(
        title: message,
        leading: const GroupedIconTile(
          Icons.warning_amber_rounded,
          tint: AppTint.tea,
        ),
        value: action?.label,
        onTap: action?.onTap,
      ),
    ],
  );
}

/// 書籍資訊分組：來源（含書源狀態）、分類、字數、最新章節。
class BookInfoDetails extends StatelessWidget implements GroupedSkeletonItem {
  final Book book;

  /// 來源那一列右側的書源狀態（本地書沒有）。
  final Widget statusChip;
  final Widget? mineScan;
  final VoidCallback? onShowSourceOptions;

  const BookInfoDetails({
    super.key,
    required this.book,
    required this.statusChip,
    this.mineScan,
    this.onShowSourceOptions,
  });

  static const String _originLabel = '來源';

  // 已讀到最新章才揭開頁首的章名。不同章可能同名，章數已知時也要核對位置。
  static bool atLatestChapter(Book book) =>
      book.hasStartedReading &&
      book.durChapterTitle == book.latestChapterTitle &&
      (book.totalChapterNum == 0 ||
          book.chapterIndex + 1 >= book.totalChapterNum);

  /// 來源那一列扣掉標題與狀態標籤後，書源名稱最寬多少：字放大時名稱收窄、
  /// 拖著看，標題不被擠成直的，狀態標籤也不超出卡片。
  double? _originMaxWidth(BuildContext context) {
    final chip = statusChip;
    if (chip is! SourceStatusChip) return null;
    final screen = MediaQuery.sizeOf(context).width;
    final row =
        screen -
        ReadableWidth.sideOf(screen) * 2 -
        (AppGrouped.margin + AppGrouped.rowPadding) * 2;
    final title = GroupedItemShape.textSize(
      context,
      UiLanguageText.convert(context, _originLabel),
      style: AppTextStyles.bodyBase,
      maxWidth: double.infinity,
    ).width;
    final trailing = chip.skeletonShape(context, width: double.infinity).width!;
    return math.max(
      0,
      row -
          title -
          trailing -
          AppSpacing.md * 2 -
          AppSpacing.sm -
          GroupedRow.chevronSize -
          1,
    );
  }

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedItemShape.of(build(context), context: context, width: width);

  @override
  Widget build(BuildContext context) {
    final kind = StringUtils.kindLabels(context.zh(book.kind ?? '')).join('、');
    final wordCount = StringUtils.displayWordCount(book.wordCount, book.kind);
    final hide =
        context.watch<SettingsProvider?>()?.hideUnreadChapterTitles ?? false;
    final latest = hide && !atLatestChapter(book)
        ? ''
        : context.zh(book.latestChapterTitle ?? '').trim();
    return GroupedSection(
      children: [
        GroupedRow(
          title: _originLabel,
          value: book.originName,
          valueMaxWidth: book.isLocal ? null : _originMaxWidth(context),
          translateValue: false,
          trailing: book.isLocal ? null : statusChip,
          showChevron: !book.isLocal,
          onTap: book.isLocal ? null : onShowSourceOptions,
        ),
        if (kind.isNotEmpty)
          GroupedRow(title: '分類', value: kind, translateValue: false),
        if (wordCount.isNotEmpty) GroupedRow(title: '字數', value: wordCount),
        if (latest.isNotEmpty)
          GroupedRow(title: '最新章節', value: latest, translateValue: false),
        ?mineScan,
      ],
    );
  }
}

/// 簡介分組。一段一段排：骨架可以先排前幾段、其餘分幾幀補，資料到了換上
/// 內容時每一段都已經排過（一整篇當一段字排的話，長簡介要一口氣排完）。
/// 讀屏照舊當成一段唸。
class BookInfoIntro extends StatelessWidget implements GroupedSkeletonItem {
  BookInfoIntro({Key? key, required Book book})
    : this.lines(linesOf(book), key: key);

  /// 只排 [lines] 這幾段（[linesOf] 的前幾段）。
  const BookInfoIntro.lines(this.lines, {super.key});

  final List<String> lines;

  /// 簡介的每一段，沒有簡介時是空的。使用者改過的（customIntro）優先，書源
  /// 更新不會蓋掉。
  static List<String> linesOf(Book book) {
    final intro = book.getShownIntro();
    return intro.isEmpty ? const [] : intro.split('\n');
  }

  static final TextStyle _style = AppTextStyles.bodyBase.copyWith(height: 1.6);

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedItemShape.of(build(context), context: context, width: width);

  @override
  Widget build(BuildContext context) => GroupedSection(
    children: [
      GroupedContent(
        child: _Paragraphs(
          lines.isEmpty
              ? [UiLanguageText.convert(context, '沒有簡介')]
              : [for (final line in lines) context.zh(line)],
          style: _style.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ),
    ],
  );
}

class _Paragraphs extends StatelessWidget implements GroupedSkeletonItem {
  const _Paragraphs(this.lines, {required this.style});

  final List<String> lines;
  final TextStyle style;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    var height = 0.0;
    final marks = <SkeletonShape>[];
    for (final line in lines) {
      final shape = GroupedItemShape.text(
        context,
        line,
        style: style,
        width: width,
        fill: true,
        ellipsized: true,
      );
      marks.addAll(shape.marksAt(Offset(0, height)));
      height += shape.height;
    }
    return GroupedItemShape(height, marks: marks);
  }

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final line in lines) UiText(line, translate: false, style: style),
      ],
    ),
  );
}
