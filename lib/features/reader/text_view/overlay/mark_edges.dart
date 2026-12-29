import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;

/// 朗讀高亮與標註底色的四邊離字多遠。
abstract final class MarkEdges {
  /// 左右外面有空白時離字墨多遠。
  static const double pad = 4;

  /// 漢字與數字的字墨中心在基線上方幾個字高（同 `RenderInkCentered`）。
  static const double _inkCenter = 0.38;

  /// 一行底色最多幾個字高。行距 1.6 以內（排版還會進位一點）就是一整行高，上下
  /// 兩行正好相接。
  static const double _height = 1.7;

  /// 一行底色的上下緣：以字墨為中心，不超過一行高，上下兩行才不會疊到。
  static ({double top, double bottom}) around({
    required double baseline,
    required double em,
    required double lineHeight,
  }) {
    final center = baseline - _inkCenter * em;
    final half = math.min(lineHeight, _height * em) / 2;
    return (top: center - half, bottom: center + half);
  }

  /// [text] 裡從第 [start] 個字開始的底色，左緣比字格的左緣往外多少；負的是
  /// 往內收。
  static double before(
    String text,
    int start, {
    required double em,
    required bool atLineStart,
  }) => _outset(
    own: _gapsAt(text, start).left * em,
    beside: atLineStart || start <= 0 || text.codeUnitAt(start - 1) == _newline
        ? null
        : (_blankAt(text, start - 1) ?? _gapsAt(text, start - 1).right) * em,
  );

  /// 同 [before]，[text] 裡到第 [end] 個字為止（不含）的底色的右緣。
  static double after(
    String text,
    int end, {
    required double em,
    required bool atLineEnd,
  }) => _outset(
    own: _gapsAt(text, end - 1).right * em,
    beside: atLineEnd || end >= text.length || text.codeUnitAt(end) == _newline
        ? null
        : (_blankAt(text, end) ?? _gapsAt(text, end).left) * em,
  );

  /// 離字墨 [pad]，但不超過自己字格裡的留白 [own] 加隔壁的留白 [beside]：
  /// 兩個漢字緊鄰時停在字格的交界，不蓋到隔壁的字。[beside] 是 null 時外面
  /// 沒有字。
  static double _outset({required double own, required double? beside}) =>
      (beside == null ? pad : math.min(pad, own + beside)) - own;

  static const int _newline = 0x0A;

  /// 隔壁是空格時整格都是留白，單位是字高；不是空格時 null。
  static double? _blankAt(String text, int offset) =>
      switch (text.codeUnitAt(offset)) {
        0x20 || 0xA0 => 0.25,
        0x3000 => 1,
        _ => null,
      };

  static ({double left, double right}) _gapsAt(String text, int offset) =>
      offset < 0 || offset >= text.length
      ? _noGap
      : kPunctuationGaps[text.codeUnitAt(offset)] ??
            (_openBrackets.contains(text[offset])
                ? (left: _bracketGap, right: 0)
                : _closeBrackets.contains(text[offset])
                ? (left: 0, right: _bracketGap)
                : _noGap);

  static const ({double left, double right}) _noGap = (left: 0, right: 0);

  /// 內建標點字型沒有的全形括號由正文字型畫，字墨都靠裡側、外側空出約半格；
  /// 各家字型 0.38 到 0.73 不等，取半格再加 [pad] 都不會切到筆畫。
  static const double _bracketGap = 0.5;
  static const String _openBrackets = '（《〈【［｛〔〖';
  static const String _closeBrackets = '）》〉】］｝〕〗';
}

/// 內建標點字型（`NightReaderPunct`）的字佔滿一格、字墨只佔中間或一角：左右
/// 各空出幾分之一個字高。底色的頭尾照字墨量，不照字格。
///
/// 數字從字型量出，粗體的字墨略寬、差不到 0.04。沒列的字當成佔滿一格。
/// `test/features/reader/text_view/mark_edges_test.dart` 拿字型核對。
@visibleForTesting
const Map<int, ({double left, double right})> kPunctuationGaps = {
  0x2026: (left: 0.09, right: 0.09), // …
  0x3001: (left: 0.34, right: 0.34), // 、
  0x3002: (left: 0.34, right: 0.34), // 。
  0x300C: (left: 0.50, right: 0.17), // 「
  0x300D: (left: 0.17, right: 0.50), // 」
  0x300E: (left: 0.50, right: 0.13), // 『
  0x300F: (left: 0.13, right: 0.50), // 』
  0xFF01: (left: 0.41, right: 0.41), // ！
  0xFF0C: (left: 0.38, right: 0.39), // ，
  0xFF1A: (left: 0.41, right: 0.41), // ：
  0xFF1B: (left: 0.38, right: 0.39), // ；
  0xFF1F: (left: 0.25, right: 0.24), // ？
};
