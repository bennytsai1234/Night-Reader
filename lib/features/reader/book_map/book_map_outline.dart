import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show VoidCallback;

/// 正文一行大約多少字、行與段多高，照閱讀器目前的排版。
typedef BookMapMetrics = ({
  /// 一行放得下幾個全形字。
  int lineChars,

  /// 一行多高（含行距）。
  double lineExtent,

  /// 段與段之間多空的高度。
  double paragraphGap,

  /// 段首空幾個字。
  int indent,
});

/// 一章的段落輪廓：每一行在章裡的高低與長短，照字數估、不排版。
final class BookMapOutline {
  BookMapOutline._(this._lines, this.lineShare, this.height, this.textLength);

  factory BookMapOutline.fromParagraphs(
    Iterable<String> paragraphs,
    BookMapMetrics metrics,
  ) {
    final tops = <double>[];
    final spans = <double>[];
    var y = metrics.lineExtent * 2.5;
    var length = 0;
    for (final paragraph in paragraphs) {
      final chars = paragraph.length;
      if (chars == 0) continue;
      length += chars;
      var left = metrics.indent;
      var remaining = chars + metrics.indent;
      while (remaining > 0) {
        final end = math.min(remaining, metrics.lineChars);
        tops.add(y);
        spans
          ..add(left / metrics.lineChars)
          ..add(math.max(end, left + 1) / metrics.lineChars);
        y += metrics.lineExtent;
        remaining -= metrics.lineChars;
        left = 0;
      }
      y += metrics.paragraphGap;
    }
    final lines = Float32List(tops.length * 3);
    for (var i = 0; i < tops.length; i++) {
      lines[i * 3] = tops[i] / y;
      lines[i * 3 + 1] = spans[i * 2];
      lines[i * 3 + 2] = spans[i * 2 + 1];
    }
    return BookMapOutline._(lines, metrics.lineExtent / y, y, length);
  }

  /// 每行三個數：上緣在章裡的比例、左右緣在一行裡的比例。
  final Float32List _lines;

  /// 一行佔整章多高（0 到 1）。
  final double lineShare;

  /// 照正文大小排出來大約多高。
  final double height;

  /// 正文有幾個字，落點換成字的位置時用。
  final int textLength;

  int get lineCount => _lines.length ~/ 3;
  double topOf(int line) => _lines[line * 3];
  double leftOf(int line) => _lines[line * 3 + 1];
  double rightOf(int line) => _lines[line * 3 + 2];
}

/// 落點附近那幾章的輪廓：照離落點多近，從手機裡已有的正文讀，讀到的字排隊
/// 等 [prepare] 在一幀剩下的時間裡切成輪廓。最多留 [_capacity] 章。
final class BookMapOutlines {
  BookMapOutlines({
    required this._metrics,
    required this._readStored,
    required this._onTextArrived,
  });

  static const int _capacity = 48;
  static const int _concurrent = 4;

  final BookMapMetrics _metrics;

  /// 讀這一章存在手機裡的正文；沒有時是 null。
  final Future<String?> Function(int chapter) _readStored;
  final VoidCallback _onTextArrived;

  final Map<int, BookMapOutline> _ready = {};
  final Map<int, String> _arrived = {};
  final Set<int> _reading = {};

  /// 讀過、手機裡沒有正文的章，不再讀。
  final Set<int> _missing = {};
  List<int> _wanted = const [];
  bool _held = false;
  bool _disposed = false;

  BookMapOutline? operator [](int chapter) => _ready[chapter];

  bool get hasWork => _arrived.isNotEmpty;

  /// 已經在記憶體裡的正文，直接切成輪廓。
  BookMapOutline add(int chapter, Iterable<String> paragraphs) {
    final outline = BookMapOutline.fromParagraphs(paragraphs, _metrics);
    if (outline.lineCount == 0) {
      // 分卷、只有插圖的章節沒有文字線條，照章的底色畫。
      _ready.remove(chapter);
      _missing.add(chapter);
    } else {
      _keep(chapter, outline);
    }
    return outline;
  }

  /// 現在想看 [chapters]，照順序是由近到遠；還沒讀的開始讀。
  void want(List<int> chapters) {
    _wanted = chapters;
    _held = false;
    _readMore();
  }

  /// 鏡頭在動：不再開始讀，等下一次 [want]。
  void hold() => _held = true;

  void _readMore() {
    for (final chapter in _wanted) {
      if (_disposed || _held || _reading.length >= _concurrent) return;
      if (_ready.containsKey(chapter) ||
          _arrived.containsKey(chapter) ||
          _missing.contains(chapter) ||
          !_reading.add(chapter)) {
        continue;
      }
      unawaited(_read(chapter));
    }
  }

  Future<void> _read(int chapter) async {
    String? text;
    try {
      text = await _readStored(chapter);
    } catch (_) {
      // 讀不到就照沒有正文畫，只有長度。
    }
    _reading.remove(chapter);
    if (_disposed) return;
    if (text == null || text.isEmpty) {
      _missing.add(chapter);
    } else {
      _arrived[chapter] = text;
      _onTextArrived();
    }
    _readMore();
  }

  /// 切一章；傳回哪一章，沒有等著的是 null。
  int? prepare() {
    if (_arrived.isEmpty) return null;
    final chapter = _arrived.keys.first;
    final text = _arrived.remove(chapter)!;
    final outline = add(chapter, text.split('\n').map((line) => line.trim()));
    return outline.lineCount == 0 ? null : chapter;
  }

  void _keep(int chapter, BookMapOutline outline) {
    _ready
      ..remove(chapter)
      ..[chapter] = outline;
    if (_ready.length > _capacity) {
      final near = _wanted.toSet();
      final oldest = _ready.keys.firstWhere(
        (kept) => !near.contains(kept),
        orElse: () => _ready.keys.first,
      );
      _ready.remove(oldest);
    }
  }

  void dispose() {
    _disposed = true;
    _wanted = const [];
    _arrived.clear();
    _ready.clear();
  }
}
