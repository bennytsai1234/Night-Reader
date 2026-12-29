import 'package:night_reader/core/storage/reader_layout_cache.dart';

import '../core/text_view_types.dart';
import '../measure/chapter_plan_disk_cache.dart';

/// 一本書的換行計畫磁碟快取（位置與清理見
/// [ReaderLayoutCache]）。
///
/// 只用來加速：讀不到、寫不進去都當作沒有快取，不會讓章節載入或排版
/// 失敗。第一次用到時才打開。
final class LayoutDiskCache {
  LayoutDiskCache({required this.bookUrl});

  final String bookUrl;
  ChapterPlanDiskCache? _plans;

  /// [text] 在 [fingerprint] 下存過的換行計畫；沒有或對不上時回傳 null。
  ///
  /// 有插圖的章節不存換行計畫：插圖的高度還看正文區多高、手機的
  /// 像素密度，不在 [StyleFingerprint] 裡（ADR 0050）。
  Future<ChapterBlocks?> readPlan(
    ChapterText text,
    StyleFingerprint fingerprint,
  ) async {
    if (text.illustrations.isNotEmpty) return null;
    try {
      final cache = await _obtainPlans();
      return await cache.read(
        bookUrl: bookUrl,
        fingerprint: fingerprint,
        text: text,
      );
    } on Exception {
      // 快取只用來省掉換行計算；取不到就照常排版，不能讓章節載入失敗。
      return null;
    }
  }

  Future<void> writePlan(
    ChapterBlocks blocks,
    StyleFingerprint fingerprint,
  ) async {
    if (blocks.hasIllustrations) return;
    try {
      final cache = await _obtainPlans();
      await cache.write(
        bookUrl: bookUrl,
        fingerprint: fingerprint,
        blocks: blocks,
      );
    } on Exception {
      // 寫不進去只是下次要重算換行，不影響這次排版。
    }
  }

  Future<ChapterPlanDiskCache> _obtainPlans() async {
    final existing = _plans;
    if (existing != null) return existing;
    return _plans = ChapterPlanDiskCache(
      baseDirectory: await ReaderLayoutCache.baseDirectory(),
      buildSignature: await ReaderLayoutCache.currentBuild(),
    );
  }
}
