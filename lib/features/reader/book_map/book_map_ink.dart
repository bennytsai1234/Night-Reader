import 'dart:ui';

import 'package:flutter/foundation.dart' show immutable;
import 'package:night_reader/features/reader/book_map/book_map_layout.dart';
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
    required this.label,
    required this.home,
    required this.onHome,
  });

  factory BookMapInk.of(StylePalette palette, BookMapLook look) {
    final paper = palette.readerBackground;
    final text = palette.readerText;
    final dark = palette.brightness == Brightness.dark;
    Color on(Color color, double strength) =>
        Color.lerp(paper, color, strength)!;
    // 聽過用冷色，和字色、點綴色都分得開；淺色的紙上要深一點。
    final heard = dark ? const Color(0xFF5FB4CC) : const Color(0xFF2F7F98);
    return switch (look) {
      // 燈火：看過的是點綴色的暖光。
      BookMapLook.scroll => BookMapInk._(
        paper: paper,
        seen: on(
          Color.lerp(palette.highlight, text, dark ? .35 : .25)!,
          dark ? .92 : .95,
        ),
        before: on(
          Color.lerp(palette.highlight, text, dark ? .35 : .25)!,
          dark ? .48 : .5,
        ),
        heard: on(heard, .9),
        unread: on(text, dark ? .2 : .16),
        label: text,
        home: palette.primary,
        onHome: paper,
      ),
      // 墨色：看過的就是正文的字色，越淡越久以前。
      BookMapLook.tiles => BookMapInk._(
        paper: paper,
        seen: on(text, dark ? .92 : .82),
        before: on(text, dark ? .46 : .42),
        heard: on(heard, .85),
        unread: on(text, dark ? .15 : .12),
        label: text,
        home: palette.highlight,
        onHome: const Color(0xFF241800),
      ),
      // 主色：看過的是介面的主色。
      BookMapLook.volumes => BookMapInk._(
        paper: paper,
        seen: on(palette.primary, .92),
        before: on(palette.primary, .45),
        heard: on(heard, .9),
        unread: on(text, dark ? .17 : .13),
        label: text,
        home: text,
        onHome: paper,
      ),
    };
  }

  final Color paper;
  final Color seen;
  final Color before;
  final Color heard;
  final Color unread;
  final Color label;

  /// 原處的標示與寫在它上面的字。
  final Color home;
  final Color onHome;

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
      other.label == label &&
      other.home == home &&
      other.onHome == onHome;

  @override
  int get hashCode =>
      Object.hash(paper, seen, before, heard, unread, label, home, onHome);
}
