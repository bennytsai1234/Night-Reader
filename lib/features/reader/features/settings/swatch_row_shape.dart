import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

/// 一排圓形色票、底下寫名稱的骨架：每一格寬 [columns]，色票與名稱在格裡
/// 置中，格與格之間隔 [gap]。一排會左右捲動時給看得到的寬 [viewport]：
/// 整個在外面的不畫，切在邊上的裁在邊上，和實際內容一樣。
GroupedItemShape swatchRowShape({
  required List<GroupedItemShape> labels,
  required List<double> columns,
  required double gap,
  required double swatchSize,
  double viewport = double.infinity,
}) {
  final marks = <SkeletonShape>[];
  var left = 0.0;
  for (var i = 0; i < labels.length; i++) {
    final column = columns[i];
    marks.add(
      SkeletonShape(
        Rect.fromLTWH(
          left + (column - swatchSize) / 2,
          0,
          swatchSize,
          swatchSize,
        ),
        radius: AppRadius.pillShape,
      ),
    );
    marks.addAll(
      labels[i].marksAt(
        Offset(
          left + (column - labels[i].width!) / 2,
          swatchSize + AppSpacing.xs,
        ),
      ),
    );
    left += column + gap;
  }
  final height = swatchSize + AppSpacing.xs + labels.first.height;
  return GroupedItemShape(
    height,
    marks: [
      for (final mark in marks)
        if (mark.rect.right <= viewport)
          mark
        else if (mark.rect.left < viewport)
          SkeletonShape(
            mark.rect,
            radius: mark.radius,
            clip: Rect.fromLTRB(0, 0, viewport, height),
          ),
    ],
  );
}
