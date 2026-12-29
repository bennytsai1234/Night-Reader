import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';

final class MeasurementStore {
  final Map<MeasurementNamespace, Map<BlockKey, BlockMetrics>> _metrics =
      <MeasurementNamespace, Map<BlockKey, BlockMetrics>>{};

  BlockMetrics? get(MeasurementNamespace namespace, BlockKey key) {
    return _metrics[namespace]?[key];
  }

  /// 回捲重排時文件仍持有原尺寸。數值相同就讓量測表和畫面沿用同一份。
  BlockMetrics put(
    MeasurementNamespace namespace,
    BlockKey key,
    BlockMetrics metrics,
  ) {
    final byBlock = _metrics[namespace] ??= <BlockKey, BlockMetrics>{};
    final existing = byBlock[key];
    if (existing != null && existing == metrics) return existing;
    byBlock[key] = metrics;
    return metrics;
  }

  void invalidateNamespace(MeasurementNamespace namespace) {
    _metrics.remove(namespace);
  }

  void invalidateChapter(int chapterIndex) {
    for (final namespace in _metrics.values) {
      namespace.removeWhere((key, _) => key.chapterIndex == chapterIndex);
    }
  }

  int count(MeasurementNamespace namespace) => _metrics[namespace]?.length ?? 0;
}
