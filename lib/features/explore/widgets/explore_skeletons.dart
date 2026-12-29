import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import 'explore_book_item.dart';

/// 發現頁書源清單的骨架：照書源數（[count]）畫一張分組卡片，每列畫右側的
/// 展開箭頭；手上已經有書源（重新讀取）時照 [names] 畫名稱，第一次讀取時
/// 名稱沒有記下，留白。沒有紀錄時不畫。
class ExploreSourceListSkeleton extends StatelessWidget {
  const ExploreSourceListSkeleton({
    super.key,
    required this.padding,
    this.count,
    this.names = const [],
  });

  /// 與書源清單相同的內距。
  final EdgeInsets padding;

  /// 要畫的列數；null 是沒有紀錄。
  final int? count;

  /// 手上已有的書源名稱，依列的順序；第一次讀取時是空的。
  final List<String> names;

  @override
  Widget build(BuildContext context) {
    final count = this.count ?? 0;
    final line =
        MediaQuery.textScalerOf(context)
            .scale(AppTextStyles.bodyBase.fontSize!) *
        1.3;
    final rowHeight = math.max(
      AppGrouped.rowMinHeight,
      math.max(line, ExpandChevron.size) + AppSpacing.md * 2,
    );
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final fill = _countToFill(constraints, padding, rowHeight);
          final rows = math.min(count, fill);
          final cardCount = count > fill ? rows + 1 : rows;
          return ListView.builder(
            // 骨架呼吸時整片每一幀都重畫，每列各一層只多了每一幀的開銷。
            addRepaintBoundaries: false,
            physics: const NeverScrollableScrollPhysics(),
            padding: padding,
            itemCount: rows,
            itemBuilder: (context, index) => GroupedSliceItem(
              index: index,
              count: cardCount,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: AppGrouped.rowMinHeight,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppGrouped.rowPadding,
                    vertical: AppSpacing.md,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: index < names.length
                            ? LayoutBuilder(
                                builder: (context, constraints) {
                                  final text = GroupedItemShape.text(
                                    context,
                                    names[index],
                                    style: AppTextStyles.bodyBase.copyWith(
                                      height: 1.3,
                                    ),
                                    width: constraints.maxWidth,
                                    maxLines: 1,
                                  );
                                  return SkeletonShapes(
                                    height: text.height,
                                    shapes: (_) => text.marks,
                                  );
                                },
                              )
                            // 名稱那一行的高度，字留白。
                            : SizedBox(height: line),
                      ),
                      // 真正的發現書源列右側永遠有一個展開箭頭。
                      const TrailingGlyph(
                        size: ExpandChevron.size,
                        drawnTo: ExpandChevron.drawnTo,
                        child: SkeletonBox(
                          width: ExpandChevron.size,
                          height: ExpandChevron.size,
                          borderRadius: BorderRadius.all(Radius.circular(5.5)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 發現分類書單一列的高度：書列在骨架底下排隊建立時佔的位置。和
/// [ExploreBookItem] 同一個橫向空間、字級與條件：書名最多兩行，作者等資料
/// 固定一行，最新章節存在時才多一行；列高於封面時跟著長高。
double exploreBookRowHeight(
  BuildContext context,
  SearchBook book, {
  bool isInBookshelf = false,
}) {
  final titleStyle = AppTextStyles.bodyBase.copyWith(
    height: 1.3,
    fontWeight: FontWeight.w600,
  );
  final metaStyle = AppTextStyles.bodySm.copyWith(height: 1.35);
  var width =
      math.min(MediaQuery.sizeOf(context).width, ReadableWidth.maxWidth) -
      AppGrouped.margin * 2 -
      ExploreBookItem.coverWidth -
      AppSpacing.lg;
  if (isInBookshelf) {
    // 書名右邊的「書架」膠囊：同樣的字級與水平內距。
    final label = GroupedItemShape.text(
      context,
      '書架',
      style: AppTextStyles.labelXs.copyWith(
        height: 1.3,
        fontWeight: FontWeight.w600,
      ),
      width: double.infinity,
      maxLines: 1,
    );
    width -= AppSpacing.sm + label.width! + AppSpacing.sm * 2;
  }
  final title = GroupedItemShape.text(
    context,
    context.zh(book.name),
    style: titleStyle,
    width: width,
    maxLines: 2,
  );
  final metaHeight =
      MediaQuery.textScalerOf(context).scale(metaStyle.fontSize!) *
      metaStyle.height!;
  var textHeight = title.height + 2 + metaHeight;
  if (book.latestChapterTitle case final chapter? when chapter.isNotEmpty) {
    textHeight +=
        2 +
        GroupedItemShape.text(
          context,
          '最新：${context.zh(chapter)}',
          style: metaStyle,
          width: width,
          maxLines: 1,
        ).height;
  }
  return math.max(ExploreBookItem.coverHeight, textHeight) + AppSpacing.md * 2;
}

/// 從頂端內距排到畫面底緣要幾列。底部內距只是捲到底時多留的空白，真正的
/// 清單在它上面照樣有列，骨架也要畫到底緣。
int _countToFill(BoxConstraints constraints, EdgeInsets padding, double row) {
  final extent = constraints.maxHeight - padding.top;
  return extent <= 0 ? 1 : (extent / row).ceil();
}
