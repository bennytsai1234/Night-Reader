import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_unavailable_message.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';

/// 匯入的 TXT 至少要有一塊正文排進畫面，載入失敗同樣會移除遮罩。
bool readerTextReady() {
  for (final element in find.byType(ReaderUnavailableMessage).evaluate()) {
    fail('匯入的正文無法閱讀：${(element.widget as ReaderUnavailableMessage).message}');
  }
  for (final element in find.byType(LoadingVeil).evaluate()) {
    if ((element.widget as LoadingVeil).controller.isVisible) return false;
  }
  for (final block in visibleReaderBlocks()) {
    final entry = block.paragraphCache.acquireEntry(
      block.blockKey,
      block.epoch,
    );
    if (entry != null &&
        entry.illustration == null &&
        entry.paragraph.longestLine > 0) {
      return true;
    }
  }
  return false;
}

/// 排進目前視窗的正文或插圖，排除預排在可視範圍外的區塊。
Iterable<CachedBlockWidget> visibleReaderBlocks() sync* {
  for (final element in find.byType(CachedBlockWidget).evaluate()) {
    final box = element.renderObject! as RenderBox;
    if (!box.hasSize || box.size.isEmpty) continue;
    final viewport = RenderAbstractViewport.of(box);
    final rect = MatrixUtils.transformRect(
      box.getTransformTo(viewport),
      box.paintBounds,
    );
    if (!viewport.paintBounds.overlaps(rect)) continue;
    yield element.widget as CachedBlockWidget;
  }
}
