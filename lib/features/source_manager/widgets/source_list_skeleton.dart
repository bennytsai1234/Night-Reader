import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import 'source_item_tile.dart';

/// 骨架畫一列書源要知道的字：和 [SourceItemTile] 顯示的同一份。讀完書源時
/// 記下前面幾列（`SourceManagerProvider`），下次打開書源管理、書源還沒讀到
/// 前照它畫，換場時每一條剛好換成那段字（ADR 0024，同書架記下書名）。
@immutable
class SourceRowLook {
  const SourceRowLook({
    required this.name,
    required this.url,
    this.group,
    this.hasExplore = false,
    this.health,
    this.tags = const [],
    this.error,
  });

  factory SourceRowLook.of(BookSource source) {
    final health = source.runtimeHealth;
    return SourceRowLook(
      name: source.bookSourceName,
      url: source.bookSourceUrl,
      group: sourceGroupLabel(source),
      hasExplore: source.hasExploreUrl,
      health: health.category == SourceHealthCategory.healthy
          ? null
          : health.label,
      tags: sourceFunctionTags(source),
      error: sourceErrorLine(source),
    );
  }

  final String name;
  final String url;

  /// 名稱右邊的分組膠囊；沒有分組是 null。
  final String? group;

  /// 名稱右邊的「有發現」小圓點。
  final bool hasExplore;

  /// 名稱右邊的狀態標記（例如「搜尋失效」）；正常是 null。
  final String? health;
  final List<String> tags;

  /// 網址下面的錯誤提示。
  final String? error;

  List<Object?> toJson() => [name, url, group, hasExplore, health, tags, error];

  /// 讀不懂（型別不對）時丟出例外，由讀紀錄的地方當作沒有紀錄。
  factory SourceRowLook.fromJson(Object? json) {
    final list = json! as List<dynamic>;
    final health = list[4] as String?;
    return SourceRowLook(
      name: list[0] as String,
      url: list[1] as String,
      // 舊版記下的是原樣的分組，照現在書源列的顯示整理過才對得上。
      group: groupLabelOf(list[2] as String?, hasStatus: health != null),
      hasExplore: list[3] as bool,
      health: health,
      tags: [for (final tag in list[5] as List<dynamic>) tag as String],
      error: list[6] as String?,
    );
  }
}

/// 書源管理的載入骨架：只畫上次記下的那幾列（[SourceRowLook]），列數不超
/// 過上次的書源數（[count]）；沒有紀錄或紀錄外的列不知道寫什麼，留白
/// （docs/design/loading.md「記住上次的版面」）。
class SourceListSkeleton extends StatelessWidget {
  const SourceListSkeleton({
    super.key,
    required this.padding,
    required this.count,
    this.rows = const [],
    this.progressOf,
  });

  final EdgeInsets padding;
  final int? count;
  final List<SourceRowLook> rows;
  final SourceCheckProgress? Function(String url)? progressOf;

  /// 書源到齊後，內容排隊建構時的空位也照同一列的真正形狀留高度。
  static double rowHeightFor(
    BuildContext context,
    BookSource source, {
    SourceCheckProgress? progress,
  }) {
    final width = math.min(
      MediaQuery.sizeOf(context).width,
      ReadableWidth.maxWidth,
    );
    return _sourceRowShape(
      context,
      width - AppGrouped.margin * 2,
      source: SourceRowLook.of(source),
      progress: progress,
    ).height;
  }

  static double _tagHeightOf(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(AppTextStyles.labelXs.fontSize!) *
          1.15 +
      4;

  @override
  Widget build(BuildContext context) {
    final total = count ?? 0;
    final shown = math.min(rows.length, total);
    // 後面還有沒畫的書源時，最後一列骨架的卡片下緣不收圓角。
    final cardCount = total > shown ? shown + 1 : shown;
    return ExcludeSemantics(
      child: ListView.builder(
        addRepaintBoundaries: false,
        physics: const NeverScrollableScrollPhysics(),
        padding: padding,
        itemCount: shown,
        itemBuilder: (context, index) => GroupedSliceItem(
          index: index,
          count: cardCount,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final look = rows[index];
              final shape = _sourceRowShape(
                context,
                constraints.maxWidth,
                source: look,
                progress: progressOf?.call(look.url),
              );
              return SkeletonShapes(
                height: shape.height,
                shapes: (_) => shape.marks,
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 與 SourceItemTile 的實際 Row/Column 共用間距與字級。所有標記都相對
/// 卡片列左上角；卡片底色和圓角由 GroupedSliceItem 畫。
GroupedItemShape _sourceRowShape(
  BuildContext context,
  double width, {
  required SourceRowLook source,
  SourceCheckProgress? progress,
}) {
  final titleStyle = AppTextStyles.bodyBase.copyWith(
    height: 1.3,
    fontWeight: FontWeight.w500,
  );
  final urlStyle = AppTextStyles.bodySm.copyWith(height: 1.3);
  final labelStyle = AppTextStyles.labelXs.copyWith(height: 1.15);
  final errorStyle = AppTextStyles.labelSm.copyWith(height: 1.3);
  final labelHeight = SourceListSkeleton._tagHeightOf(context);
  final textWidth = math.max(
    0.0,
    width -
        AppGrouped.rowPadding * 2 -
        AppSpacing.md -
        GroupedSwitch.trackWidth,
  );
  final marks = <SkeletonShape>[];
  final left = AppGrouped.rowPadding;

  GroupedItemShape text(
    String value,
    TextStyle style,
    double maxWidth, {
    int maxLines = 1,
  }) => GroupedItemShape.text(
    context,
    value,
    style: style,
    width: math.max(0.0, maxWidth),
    maxLines: maxLines,
  );

  void placeholder(
    double x,
    double y,
    double w,
    double h, {
    BorderRadius radius = AppRadius.cardXs,
  }) {
    if (w <= 0 || h <= 0) return;
    marks.add(SkeletonShape(Rect.fromLTWH(x, y, w, h), radius: radius));
  }

  (double, double) pill(
    String label,
    TextStyle style,
    double maxWidth,
    double horizontal,
  ) {
    final shape = text(label, style, maxWidth - horizontal);
    return (math.min(maxWidth, shape.width! + horizontal), shape.height + 4);
  }

  final group = source.group;
  final hasGroup = group != null;
  final health = source.health;
  final hasHealth = health != null;
  final groupSize = hasGroup
      ? pill(group, labelStyle, 120, AppSpacing.sm * 2)
      : (0.0, 0.0);
  final statusSize = hasHealth
      ? pill(
          health,
          labelStyle.copyWith(fontWeight: FontWeight.w600),
          textWidth,
          AppSpacing.xs * 2,
        )
      : (0.0, 0.0);
  final hasExplore = source.hasExplore;
  final trailingWidth =
      (hasGroup ? AppSpacing.sm + groupSize.$1 : 0) +
      (hasExplore ? AppSpacing.sm + 8 : 0) +
      (hasHealth ? AppSpacing.sm + statusSize.$1 : 0);
  final nameWidth = math.max(0.0, textWidth - trailingWidth);
  final title = text(source.name, titleStyle, nameWidth);
  final url = text(source.url, urlStyle, textWidth);
  final titleHeight = [
    title.height,
    if (hasGroup) groupSize.$2,
    if (hasExplore) 8.0,
    if (hasHealth) statusSize.$2,
  ].reduce(math.max);
  var y = AppSpacing.md;
  final titleTop = y + (titleHeight - title.height) / 2;
  marks.addAll(title.marksAt(Offset(left, titleTop)));
  var right = left + title.width!;
  if (hasGroup) {
    right += AppSpacing.sm;
    placeholder(
      right,
      y + (titleHeight - groupSize.$2) / 2,
      groupSize.$1,
      groupSize.$2,
      radius: AppRadius.pillShape,
    );
    right += groupSize.$1;
  }
  if (hasExplore) {
    right += AppSpacing.sm;
    placeholder(
      right,
      y + (titleHeight - 8) / 2,
      8,
      8,
      radius: const BorderRadius.all(Radius.circular(4)),
    );
    right += 8;
  }
  if (hasHealth) {
    right += AppSpacing.sm;
    placeholder(
      right,
      y + (titleHeight - statusSize.$2) / 2,
      statusSize.$1,
      statusSize.$2,
    );
  }

  y += titleHeight + 2;
  marks.addAll(url.marksAt(Offset(left, y)));
  y += url.height + AppSpacing.xs;

  final tags = source.tags;
  var tagX = left;
  var tagY = y;
  var rows = 0;
  for (final tag in tags) {
    final tagSize = pill(tag, labelStyle, textWidth, AppSpacing.xs * 2);
    if (tagX > left && tagX + tagSize.$1 > left + textWidth) {
      tagX = left;
      tagY += labelHeight + AppSpacing.xs;
    }
    placeholder(tagX, tagY, tagSize.$1, tagSize.$2);
    tagX += tagSize.$1 + AppSpacing.xs;
    rows = rows == 0 ? 1 : rows;
  }
  if (rows > 0) y = tagY + labelHeight;

  final error = progress == null ? source.error : null;
  if (progress != null) {
    y += AppSpacing.sm;
    final symbol = progress.isFinal ? 14.0 : 12.0;
    placeholder(
      left,
      y + 2,
      symbol,
      symbol,
      radius: BorderRadius.circular(symbol / 2),
    );
    final message = text(
      progress.message,
      errorStyle.copyWith(
        fontWeight: progress.isFinal ? FontWeight.w600 : FontWeight.w500,
      ),
      textWidth - symbol - AppSpacing.sm,
      maxLines: 2,
    );
    marks.addAll(message.marksAt(Offset(left + symbol + AppSpacing.sm, y)));
    y += math.max(symbol + 2, message.height);
  }
  if (error != null) {
    y += AppSpacing.xs;
    final errorShape = text(error, errorStyle, textWidth, maxLines: 2);
    marks.addAll(errorShape.marksAt(Offset(left, y)));
    y += errorShape.height;
  }

  final height = math.max(
    y + AppSpacing.md,
    GroupedSwitch.trackHeight + AppSpacing.md * 2,
  );
  placeholder(
    width - AppGrouped.rowPadding - GroupedSwitch.trackWidth,
    (height - GroupedSwitch.trackHeight) / 2,
    GroupedSwitch.trackWidth,
    GroupedSwitch.trackHeight,
    radius: AppRadius.pillShape,
  );
  return GroupedItemShape(height, marks: marks);
}
