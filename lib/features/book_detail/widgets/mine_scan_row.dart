import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/mine_words/mine_scan.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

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

  @override
  State<MineScanRow> createState() => _MineScanRowState();
}

class _MineScanRowState extends State<MineScanRow> {
  MineScan? _scan;
  StreamSubscription<void>? _changes;
  Timer? _refresh;
  MineResult? _result;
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
    final scan = MineScan(getIt<AppDatabase>());
    _scan = scan;
    _changes ??= scan.changes.listen((_) => _scheduleRefresh());
    try {
      final result = await scan.run(widget.book, widget.words);
      if (_scan != scan) return;
      setState(() => _result = result);
    } catch (_) {
      if (_scan == scan) setState(() => _failed = true);
    } finally {
      if (_scan == scan) {
        _scan = null;
        if (_dirty) _scheduleRefresh();
      }
    }
  }

  // 整本下載時會連續寫入，集中在一輪掃完且寫入停下後才重讀。
  void _scheduleRefresh() {
    _dirty = true;
    if (_scan != null) return;
    _refresh?.cancel();
    _refresh = Timer(const Duration(seconds: 1), () {
      if (!mounted || !_visible || _cancelled) return;
      setState(() => _result = null);
      unawaited(_start());
    });
  }

  void _stop() {
    _refresh?.cancel();
    unawaited(_changes?.cancel());
    _changes = null;
    _scan?.cancel();
    _scan = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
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
      return GroupedRow(
        title: '正在掃雷',
        value: '取消',
        showChevron: false,
        onTap: () => setState(() {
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
    return GroupedRow(
      title: result.chapters.isEmpty ? '未發現雷點' : '可能踩雷',
      subtitle: result.scanned < result.total
          ? '已掃描 ${result.scanned} / ${result.total} 章'
          : null,
      value: result.chapters.isEmpty ? null : '第 ${result.chapters} 章',
    );
  }
}
