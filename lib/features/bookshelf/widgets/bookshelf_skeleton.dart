import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/shelf_look.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/features/bookshelf/provider/bookshelf_provider_base.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';

/// 書架初次載入的骨架：依目前的網格或列表畫出同樣幾何的封面與書名佔位，
/// 書到了之後換成真的書卡時版面不跳動。放在 [Skeleton] 底下才會呼吸。
///
/// 照上次記下的本數（[bookCount]）畫書卡（超出畫面的不畫）；沒有紀錄時不
/// 畫。[titles] 有記下的那幾本，書名與作者的長條照真正的文字換行與寬度畫，
/// 骨架換場時每一條剛好換成那一行字；沒記下書名的只畫封面與進度線，字留白
///
class BookshelfSkeleton extends StatelessWidget {
  const BookshelfSkeleton({
    super.key,
    required this.grid,
    required this.padding,
    this.bookCount,
    this.titles = const [],
  });

  final bool grid;

  /// 上次書架上的本數；null 表示沒有紀錄。
  final int? bookCount;

  /// 上次書架前面幾本的書名與作者，依當時的順序。
  final List<ShelfSkeletonTitle> titles;

  /// 與書架清單相同的內距（讓出玻璃頁首與底部浮動列）。
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) =>
            grid ? _buildGrid(context, constraints) : _buildList(constraints),
      ),
    );
  }

  Widget _buildGrid(BuildContext context, BoxConstraints constraints) {
    // 與書架網格相同的欄數與格寬。
    final width = constraints.maxWidth - padding.horizontal;
    final columns = BookshelfGridTile.columnsFor(width);
    final cellWidth = BookshelfGridTile.cellWidthFor(width, columns);
    final cellHeight = BookshelfGridTile.heightFor(
      cellWidth,
      MediaQuery.textScalerOf(context),
    );
    final rows = _countToFill(
      constraints.maxHeight - padding.top,
      cellHeight + BookshelfGridTile.rowGap,
    );
    return GridView.builder(
      // 骨架呼吸時整片每一幀都重畫，每格各一層只多了每一幀的開銷（Skeleton）。
      addRepaintBoundaries: false,
      physics: const NeverScrollableScrollPhysics(),
      padding: padding,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisExtent: cellHeight,
        crossAxisSpacing: BookshelfGridTile.columnGap,
        mainAxisSpacing: BookshelfGridTile.rowGap,
      ),
      itemCount: _limit(rows * columns),
      itemBuilder: (context, index) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AspectRatio(
            aspectRatio: BookshelfGridTile.coverAspectRatio,
            child: SkeletonBox(),
          ),
          const SizedBox(height: BookshelfGridTile.progressGap),
          const _ProgressLineSkeleton(),
          const SizedBox(height: BookshelfGridTile.titleGap),
          // 書名區與真的書卡一樣固定兩行高。
          SizedBox(
            height: BookshelfGridTile.titleHeightFor(
              MediaQuery.textScalerOf(context),
            ),
            child: index < titles.length
                ? Align(
                    alignment: Alignment.topLeft,
                    child: SkeletonText(
                      bookshelfTitleText(context, titles[index].name),
                      style: BookshelfGridTile.titleStyle,
                      maxLines: 2,
                      ellipsis: true,
                    ),
                  )
                : null,
          ),
        ],
      ),
    );
  }

  Widget _buildList(BoxConstraints constraints) {
    // 「列表併成一面」時書與書之間不留縫（ADR 0079）。
    final merged = ShelfLook.mergedList.value;
    final gap = merged ? 0.0 : BookshelfListCard.gap;
    final count = _countToFill(
      constraints.maxHeight - padding.top,
      BookshelfListCard.height + gap,
    );
    final shown = _limit(count);
    // 書比畫面多時最後一張骨架在分頁列底下、後面還有書，下緣不收圓角。
    final total = bookCount == shown ? shown : shown + 1;
    return ListView.builder(
      // 同 _buildGrid：骨架呼吸時整片每一幀都重畫，不每張卡各一層。
      addRepaintBoundaries: false,
      physics: const NeverScrollableScrollPhysics(),
      padding: padding,
      itemCount: shown,
      itemBuilder: (context, index) => Padding(
        padding: EdgeInsets.only(bottom: gap),
        child: _ListCardSkeleton(
          title: index < titles.length ? titles[index] : null,
          radius: merged
              ? BookshelfListCard.mergedRadius(index: index, count: total)
              : AppGrouped.cardRadius,
        ),
      ),
    );
  }

  /// 鋪滿畫面要 [fill] 個，不超過上次的本數；沒有紀錄時不畫。鋪到畫面底，
  /// 不扣底部內距：書架的書排到浮動分頁列底下，透過玻璃看得到，骨架也要在
  /// 那裡。
  int _limit(int fill) => math.min(fill, bookCount ?? 0);

  static int _countToFill(double extent, double itemExtent) =>
      extent <= 0 ? 1 : (extent / itemExtent).ceil();
}

/// 列表書卡的骨架：與 [BookshelfListCard] 同樣的紙卡、封面與兩行文字位置。
class _ListCardSkeleton extends StatelessWidget {
  const _ListCardSkeleton({this.title, required this.radius});

  final BorderRadius radius;

  /// 這一本記下的書名與作者；null 時字留白（兩行的高度照留）。
  final ShelfSkeletonTitle? title;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final author = context.zh(title?.author ?? '').trim();
    return DecoratedBox(
      decoration: BoxDecoration(
        color: chrome.groupedSurface,
        borderRadius: radius,
      ),
      child: Padding(
        padding: BookshelfListCard.padding,
        child: Row(
          children: [
            const SkeletonBox(
              width: BookshelfListCard.coverWidth,
              height: BookshelfListCard.coverHeight,
            ),
            const SizedBox(width: BookshelfListCard.textGap),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (title case final title?) ...[
                    Padding(
                      padding: author.isEmpty
                          ? BookshelfListCard.loneTitlePadding(context)
                          : EdgeInsets.zero,
                      child: SkeletonText(
                        bookshelfTitleText(context, title.name),
                        style: BookshelfListCard.titleStyle,
                        maxLines: 1,
                        ellipsis: true,
                      ),
                    ),
                    if (author.isNotEmpty) ...[
                      const SizedBox(height: BookshelfListCard.authorGap),
                      SkeletonText(
                        author,
                        style: BookshelfListCard.authorStyle,
                        maxLines: 1,
                      ),
                    ],
                  ] else ...[
                    SizedBox(
                      height:
                          AppTextStyles.lineHeightOf(
                            context,
                            BookshelfListCard.titleStyle,
                          ) +
                          BookshelfListCard.authorGap +
                          AppTextStyles.lineHeightOf(
                            context,
                            BookshelfListCard.authorStyle,
                          ),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  const _ProgressLineSkeleton(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 細進度線（[BookshelfProgressLine]）的佔位，同高、撐滿寬度。
class _ProgressLineSkeleton extends StatelessWidget {
  const _ProgressLineSkeleton();

  @override
  Widget build(BuildContext context) => const SizedBox(
    width: double.infinity,
    child: SkeletonBox(
      height: BookshelfProgressLine.height,
      borderRadius: AppRadius.pillShape,
    ),
  );
}
