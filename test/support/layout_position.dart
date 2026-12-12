// 量「版面排在哪」而不是「畫在哪」：`InkCentered` 為了把字墨放到行框正中，只改畫的
// 位置（子節點往上移約一個像素），版面位置沒動。骨架與內容的對照照版面位置量，
// 骨架條對著行框中線，字墨也在行框中線，所以兩邊要一起把這個位移還原。
import 'package:flutter/rendering.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

/// [object] 到畫面的座標轉換，不含 [RenderInkCentered] 的上移。
Matrix4 layoutTransformTo(RenderObject object) {
  var correction = 0.0;
  var child = object;
  while (child.parent != null) {
    final parent = child.parent!;
    if (parent is RenderInkCentered && child is RenderBox) {
      correction -= (child.parentData! as BoxParentData).offset.dy;
    }
    child = parent;
  }
  return Matrix4.translationValues(0, correction, 0) *
      object.getTransformTo(null);
}
