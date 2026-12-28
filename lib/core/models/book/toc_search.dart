import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/engine/reader/chinese_text_converter.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';

/// 目錄搜尋（書籍詳情與閱讀器的目錄各持有一份）：章名含搜尋字就算，不分
/// 大小寫；照原文的章名與畫面上轉過繁簡的章名都比，讀者照畫面打字也找得到。
///
/// 轉過的章名留在這裡，改一個字再找時不重轉整份目錄。不用 [ChineseDisplay]
/// 共用的快取：它只留最近兩千筆，更長的目錄照順序找一輪，每一筆都在用到
/// 之前就被擠掉，還把其他畫面的書名一起擠出去。目錄離開畫面時用 [clear]
/// 放掉。
class TocSearch {
  TocSearch({@visibleForTesting this._convert = _convertTitle});

  static String _convertTitle(String title, int convertType) =>
      const ChineseTextConverter().convert(title, convertType: convertType);

  final String Function(String title, int convertType) _convert;

  /// 上次找過的章名，和目錄一章對一章。
  final List<_Title> _titles = [];

  /// [_Title.shown] 是照哪個轉換模式轉的。
  int _convertType = 0;

  /// [chapters] 裡章名對得到 [query] 的是第幾個；[query] 是空的就全部。
  /// 有遮住的章名時只比對畫面上的章號，不讓搜尋洩露情節。
  List<int> matches(
    List<BookChapter> chapters,
    String query, {
    String? Function(int)? hiddenTitle,
  }) {
    final wanted = query.toLowerCase();
    if (wanted.isEmpty) return List.generate(chapters.length, (i) => i);
    final convertType = ChineseDisplay.mode.value;
    if (convertType != _convertType) {
      _titles.clear();
      _convertType = convertType;
    }
    // 字典還沒載入時轉換會原樣返回，不必轉、也不能留著。字典裡沒有 ASCII
    // 的字，只有 ASCII 的搜尋字在原文裡找不到，轉過的裡面也不會有。
    final convert =
        convertType != 0 &&
        ChineseUtils.isInitialized &&
        wanted.codeUnits.any((unit) => unit >= 0x80);
    if (_titles.length > chapters.length) _titles.length = chapters.length;
    final found = <int>[];
    for (var i = 0; i < chapters.length; i++) {
      // 抓正文時章名會就地改，目錄也常換成一份內容相同的新清單：逐章看章名
      // 本身有沒有變，不看清單是不是同一份。
      final raw = hiddenTitle?.call(i) ?? chapters[i].title;
      if (i == _titles.length) {
        _titles.add(_Title(raw));
      } else if (_titles[i].raw != raw) {
        _titles[i] = _Title(raw);
      }
      final title = _titles[i];
      if (title.lowered.contains(wanted) ||
          convert &&
              (title.shown ??= _convert(
                raw,
                convertType,
              ).toLowerCase()).contains(wanted)) {
        found.add(i);
      }
    }
    return found;
  }

  /// 目錄離開畫面了：放掉留著的章名。
  void clear() => _titles.clear();
}

/// 一章的章名：原文 [raw]、轉成小寫的 [lowered]，與照畫面轉過繁簡再轉成
/// 小寫的 [shown]（還沒用到時是 null）。
class _Title {
  _Title(this.raw) : lowered = raw.toLowerCase();

  final String raw;
  final String lowered;
  String? shown;
}
