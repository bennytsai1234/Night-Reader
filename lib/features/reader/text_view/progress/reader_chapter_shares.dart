import 'package:flutter/foundation.dart';

/// 每一章佔全書多少，全書進度照它算：讀到第幾章不照章數平均，照前面
/// 各章的長度加總。長度是下載好的正文的位元組數（中文一個字固定三個
/// 位元組，比例和字數一樣）；還不知道長度的章用已知各章的平均，一章都
/// 不知道時各算一份。分卷即使有卷首語也不計入全書進度。
@immutable
final class ReaderChapterShares {
  /// 每章一樣長。
  const ReaderChapterShares.even(this.chapterCount) : _starts = null;

  /// [lengths] 與章節一一對應：null 是還不知道，0 是不計入進度（分卷）。
  factory ReaderChapterShares.fromLengths(List<int?> lengths) {
    var knownBytes = 0;
    var knownCount = 0;
    for (final length in lengths) {
      if (length != null && length > 0) {
        knownBytes += length;
        knownCount++;
      }
    }
    final average = knownCount == 0 ? 1.0 : knownBytes / knownCount;
    double weight(int? length) => length?.toDouble() ?? average;

    // 照目錄順序加總，保留原有浮點取整，不另存每章權重。
    final total = lengths.fold<double>(
      0,
      (sum, length) => sum + weight(length),
    );
    if (total <= 0) return ReaderChapterShares.even(lengths.length);
    final starts = List<double>.filled(lengths.length + 1, 0);
    for (var i = 0; i < lengths.length; i++) {
      starts[i + 1] = starts[i] + weight(lengths[i]) / total;
    }
    starts[lengths.length] = 1;
    return ReaderChapterShares._(lengths.length, starts);
  }

  const ReaderChapterShares._(this.chapterCount, List<double> starts)
    : _starts = starts;

  final int chapterCount;

  /// 第 i 章開頭在全書的位置是 `_starts[i]`，最後一個是 1。
  final List<double>? _starts;

  /// 第 [chapterIndex] 章開頭在全書的位置（0 到 1）。
  double startOf(int chapterIndex) {
    if (chapterCount <= 0) return 0;
    final index = chapterIndex.clamp(0, chapterCount - 1).toInt();
    final starts = _starts;
    return starts == null ? index / chapterCount : starts[index];
  }

  /// 第 [chapterIndex] 章佔全書多少（0 到 1）。
  double shareOf(int chapterIndex) {
    if (chapterCount <= 0) return 0;
    final index = chapterIndex.clamp(0, chapterCount - 1).toInt();
    final starts = _starts;
    return starts == null
        ? 1 / chapterCount
        : starts[index + 1] - starts[index];
  }
}
