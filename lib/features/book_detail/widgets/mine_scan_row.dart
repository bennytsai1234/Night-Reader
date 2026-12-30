import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/mine_words/mine_scan.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/fade_switch.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

/// 書、書源或雷點改變就換掉這一列，舊作業不會把結果畫回來。
class MineScanRow extends StatefulWidget {
  MineScanRow({required this.book, required this.words})
    : super(
        key: ValueKey((
          book.bookUrl,
          book.origin,
          book.fileFingerprint,
          book.charset,
          words,
        )),
      );

  final Book book;
  final List<String> words;

  /// 掃描中的那一列，骨架也照它留位置。
  static GroupedRow scanning({VoidCallback? onCancel}) => GroupedRow(
    title: '正在掃雷',
    value: '取消',
    showChevron: false,
    onTap: onCancel,
  );

  @override
  State<MineScanRow> createState() => _MineScanRowState();
}

class _MineScanRowState extends State<MineScanRow> {
  MineScan? _scan;
  StreamSubscription<void>? _changes;
  Timer? _refresh;
  MineResult? _result;
  MineSeen _seen = const {};
  bool _failed = false;
  bool _cancelled = false;
  bool _dirty = false;
  bool _visible = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (_visible == visible) return;
    _visible = visible;
    if (!visible) {
      _stop();
    } else if (!_cancelled) {
      _result = null;
      unawaited(_start());
    }
  }

  Future<void> _start() async {
    if (_scan != null || !_visible || _cancelled) return;
    _dirty = false;
    _failed = false;
    final scan = MineScan(getIt<AppDatabase>(), seen: _seen);
    _scan = scan;
    _changes ??= scan.changes.listen((_) => _scheduleRefresh());
    try {
      final result = await scan.run(widget.book, widget.words);
      if (_scan != scan) return;
      _seen = scan.seen;
      setState(() => _result = result);
    } catch (error, stackTrace) {
      // 只記錯誤的種類：訊息可能帶著正文。
      AppLog.e('掃雷失敗：${error.runtimeType}', stackTrace: stackTrace);
      if (_scan == scan) setState(() => _failed = true);
    } finally {
      if (_scan == scan) {
        _scan = null;
        if (_dirty) _scheduleRefresh();
      }
    }
  }

  // 整本下載時會連續寫入：一秒內的併成一次，只補讀換過的章，掃好直接換上
  // 新的結果。不等寫入停下，舊的才不會一直留到下載完。
  void _scheduleRefresh() {
    _dirty = true;
    if (_scan != null || (_refresh?.isActive ?? false)) return;
    _refresh = Timer(const Duration(seconds: 1), () {
      if (mounted) unawaited(_start());
    });
  }

  void _stop() {
    _refresh?.cancel();
    unawaited(_changes?.cancel());
    _changes = null;
    _scan?.cancel();
    _scan = null;
    // 離開這一頁的期間可能換過正文，回來時從頭核對。
    _seen = const {};
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  /// 掃描中、結果與失敗之間淡換，列高跟著長到位，不在讀者眼前跳一下。
  @override
  Widget build(BuildContext context) {
    return SwapSwitcher(
      value: (_failed, _cancelled, _result == null, _result?.chapters),
      alignment: Alignment.topCenter,
      stretch: true,
      resize: true,
      child: _row(),
    );
  }

  Widget _row() {
    final result = _result;
    if (_failed || _cancelled) {
      return GroupedRow(
        title: _failed ? '掃雷失敗' : '已取消掃雷',
        value: '重新掃描',
        showChevron: false,
        onTap: () {
          setState(() {
            _cancelled = false;
            _result = null;
          });
          unawaited(_start());
        },
      );
    }
    if (result == null) {
      return MineScanRow.scanning(
        onCancel: () => setState(() {
          _cancelled = true;
          _stop();
        }),
      );
    }
    if (result.scanned == 0) {
      return GroupedRow(
        title: '尚無正文可掃描',
        subtitle: result.total == 0 ? null : '已掃描 0 / ${result.total} 章',
      );
    }
    return _ResultView(result);
  }
}

/// 掃完的結果：名稱和掃了幾章在同一行，踩到的章號在下面用整列的寬度換行，
/// 好幾十個也看得完，不擠在右邊。
class _ResultView extends StatelessWidget {
  const _ResultView(this.result);

  final MineResult result;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final base = AppTextStyles.bodyBase.copyWith(height: 1.3);
    return GroupedContent(
      child: ConstrainedBox(
        // 沒有章號時和旁邊的單行列一樣高。
        constraints: const BoxConstraints(
          minHeight: AppGrouped.rowMinHeight - AppSpacing.md * 2,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 字放大到一行放不下時，章數換到下一行。
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: AppSpacing.md,
              children: [
                UiText(
                  result.chapters.isEmpty ? '未發現雷點' : '可能踩雷',
                  style: base.copyWith(
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                if (result.scanned < result.total)
                  UiText(
                    '已掃描 ${result.scanned} / ${result.total} 章',
                    style: base.copyWith(color: chrome.sectionText),
                  ),
              ],
            ),
            if (result.chapters.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xs),
              DragOverflowText(
                child: UiText(
                  '第 ${result.chapters} 章',
                  maxLines: 4,
                  style: AppTextStyles.bodySm.copyWith(
                    height: 1.3,
                    color: chrome.sectionText,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
