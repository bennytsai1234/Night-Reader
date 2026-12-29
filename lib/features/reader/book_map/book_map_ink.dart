import 'dart:ui';

import 'package:flutter/foundation.dart' show immutable;
import 'package:night_reader/features/reader/book_map/book_map_trace.dart';
import 'package:night_reader/shared/theme/app_style.dart';

/// 地圖的顏色，都從介面風格的色票算，淺色與深色各自成立。
@immutable
final class BookMapInk {
  const BookMapInk._({
    required this.paper,
    required this.seen,
    required this.before,
    required this.heard,
    required this.unread,
    required this.missing,
    required this.quiet,
    required this.tag,
    required this.label,
    required this.home,
  });

  /// 看過的就是正文的字色，越久以前越淡；聽過的用冷色。整張圖只有原處用
  /// 點綴色。
  factory BookMapInk.of(StylePalette palette) {
    final paper = palette.readerBackground;
    final text = palette.readerText;
    final dark = palette.brightness == Brightness.dark;
    Color on(Color color, double strength) =>
        Color.lerp(paper, color, strength)!;
    return BookMapInk._(
      paper: paper,
      seen: on(text, dark ? .80 : .74),
      before: on(text, dark ? .44 : .38),
      // 和字色、點綴色都分得開；淺色的紙上要深一點。
      heard: on(dark ? const Color(0xFF5FB4CC) : const Color(0xFF2F7F98), .82),
      unread: on(text, dark ? .20 : .155),
      missing: on(text, dark ? .10 : .07),
      quiet: on(text, dark ? .16 : .10),
      tag: on(palette.highlight, dark ? .30 : .42),
      label: text,
      home: palette.highlight,
    );
  }

  final Color paper;
  final Color seen;
  final Color before;
  final Color heard;
  final Color unread;

  /// 還沒下載的章。
  final Color missing;

  /// 按鈕的底：紙往字色靠一點，不和地圖搶。
  final Color quiet;

  /// 原處那張標籤的底。
  final Color tag;

  /// 章名、按鈕與標籤上的字，目前位置的框。
  final Color label;

  /// 原處的書籤帶。
  final Color home;

  /// 一段主要畫成什麼顏色。後來自己看過的，就不再畫成聽過。
  Color fillOf(int marks) {
    if (marks & BookMapMark.seen != 0) return seen;
    if (marks & BookMapMark.before != 0) return before;
    if (marks & BookMapMark.heard != 0) return heard;
    return unread;
  }

  /// 以前看過、這一遍只聽過的段落：兩種都要看得出來，聽過的另畫一條。
  static bool showsHeardBeside(int marks) =>
      marks == BookMapMark.heard | BookMapMark.before;

  @override
  bool operator ==(Object other) =>
      other is BookMapInk &&
      other.paper == paper &&
      other.seen == seen &&
      other.before == before &&
      other.heard == heard &&
      other.unread == unread &&
      other.missing == missing &&
      other.quiet == quiet &&
      other.tag == tag &&
      other.label == label &&
      other.home == home;

  @override
  int get hashCode => Object.hash(
    paper,
    seen,
    before,
    heard,
    unread,
    missing,
    quiet,
    tag,
    label,
    home,
  );
}
