import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

/// ChineseUtils - 純 Dart 簡繁轉換工具
/// 使用 OpenCC 字典資料 (BSD 授權) 做正向最長匹配轉換
/// 字典載入後，轉換為同步操作，微秒級完成
class ChineseUtils {
  ChineseUtils._();

  /// 解析好的字典；null 表示還沒載入，或只收到原文（[_unparsed]）。
  static _Direction? _s2t;
  static _Direction? _t2s;

  /// [deferDictionaryData] 收到的原文，順序同 [dictionaryAssetPaths]；兩個
  /// 方向都解析好就放掉。
  static List<String>? _unparsed;

  /// 可以轉換了；只收到原文的也算，第一次轉換時才解析。
  static bool get isInitialized =>
      _unparsed != null || _s2t != null && _t2s != null;

  /// OpenCC 字典 asset 路徑，順序與 [initializeFromDictionaryData] 的參數
  /// 一一對應：STPhrases、STCharacters、TSPhrases、TSCharacters。
  static const List<String> dictionaryAssetPaths = [
    'assets/opencc/STPhrases.txt',
    'assets/opencc/STCharacters.txt',
    'assets/opencc/TSPhrases.txt',
    'assets/opencc/TSCharacters.txt',
  ];

  /// 四份字典依序接起來的 SHA-256 前 16 碼。存著轉換結果的暫存拿它認字典有沒有
  /// 換過，不必每次重算；換字典時測試會說出新的值。
  static const String dictionaryVersion = 'fb9c9d598fc72589';

  /// 在 App 啟動時呼叫一次，載入字典到記憶體。載入中再呼叫（例如搜尋要等
  /// 字典）接上同一次，不重複解析；載入失敗時下一次呼叫重試。
  static Future<void> initialize() {
    if (isInitialized) return Future.value();
    return _initializing ??= _load().whenComplete(() => _initializing = null);
  }

  static Future<void>? _initializing;

  /// 字典約 5.7 萬行，在畫面執行緒上解析會卡住好幾幀（開 App 的進場曾被
  /// 這樣卡住）；讀檔後交給背景 isolate 解析，解析好的表整份移交回來。
  static Future<void> _load() async {
    final results = await Future.wait(
      dictionaryAssetPaths.map(rootBundle.loadString),
    );
    final parsed = await Isolate.run(
      () => (s2t: _parseS2t(results), t2s: _parseT2s(results)),
    );
    _s2t ??= parsed.s2t;
    _t2s ??= parsed.t2s;
  }

  static _Direction _parseS2t(List<String> data) =>
      _Direction.parse(phrases: data[0], chars: data[1]);

  static _Direction _parseT2s(List<String> data) =>
      _Direction.parse(phrases: data[2], chars: data[3]);

  /// 用原始字典內容直接初始化。給背景 isolate 用——背景 isolate 拿不到
  /// rootBundle，由主 isolate 把字典原文（rootBundle 已快取）送過去。
  /// [dictionaryData] 順序須與 [dictionaryAssetPaths] 一致。
  static void initializeFromDictionaryData(List<String> dictionaryData) {
    if (isInitialized || dictionaryData.length != 4) return;
    _s2t = _parseS2t(dictionaryData);
    _t2s = _parseT2s(dictionaryData);
  }

  /// 同 [initializeFromDictionaryData]，但先只留著原文，哪個方向第一次要轉換
  /// 才解析那個方向。給常駐的書源 isolate 用：有四條，多半整次開 App 都不
  /// 轉換，或只轉成簡體比對書名；轉成繁體的字典佔了幾乎全部的記憶體與解析
  /// 時間。畫面與閱讀器的正文要一轉就有，用另外兩個。
  static void deferDictionaryData(List<String> dictionaryData) {
    if (isInitialized || dictionaryData.length != 4) return;
    _unparsed = dictionaryData;
  }

  /// 簡體轉繁體 (同步)
  static String s2t(String text) {
    if (text.isEmpty) return text;
    if (_unparsed case final data?) {
      _s2t ??= _parseS2t(data);
      if (_t2s != null) _unparsed = null;
    }
    return _s2t?.convert(text) ?? text;
  }

  /// 繁體轉簡體 (同步)
  static String t2s(String text) {
    if (text.isEmpty) return text;
    if (_unparsed case final data?) {
      _t2s ??= _parseT2s(data);
      if (_s2t != null) _unparsed = null;
    }
    return _t2s?.convert(text) ?? text;
  }
}

/// 一個方向的詞組與單字表。
class _Direction {
  _Direction._(this._phrases, this._lengths, this._longLengths, this._chars);

  factory _Direction.parse({required String phrases, required String chars}) {
    final lengths = Uint32List(0x10000);
    final longLengths = <int, List<int>>{};
    return _Direction._(
      _DictionaryIndex.parse(phrases, (first, length) {
        if (length < 32) {
          lengths[first] |= 1 << length;
          return;
        }
        final known = longLengths.putIfAbsent(first, () => []);
        if (!known.contains(length)) {
          known
            ..add(length)
            ..sort((a, b) => b.compareTo(a));
        }
      }),
      lengths,
      longLengths,
      _DictionaryIndex.parse(chars),
    );
  }

  final _DictionaryIndex _phrases;

  /// 每個開頭字元有哪些詞長，第 n 個位元是「有 n 個碼元的詞」。
  final Uint32List _lengths;

  /// 32 個碼元以上、[_lengths] 放不下的詞長，由長到短。內建的字典最長 16，
  /// 平常是空的。
  final Map<int, List<int>> _longLengths;
  final _DictionaryIndex _chars;

  /// 正向最長匹配轉換。每個位置只試字典裡以這個字開頭的詞長，由長到短，不從
  /// 最長詞長逐一試：書名、章名在每次重建與每次書架檢查都會轉換，逐一試會在
  /// 畫面執行緒上累積成整幀的停頓。沒有字要換時傳回原本的 [text]。
  String convert(String text) {
    StringBuffer? out;
    // 還沒寫進 [out] 的原文從這裡開始。
    var kept = 0;
    final len = text.length;
    var i = 0;
    while (i < len) {
      final unit = text.codeUnitAt(i);
      var value = -1;
      var width = 0;
      if (_longLengths.isNotEmpty) {
        for (final length in _longLengths[unit] ?? const <int>[]) {
          if (i + length > len) continue;
          width = length;
          value = _phrases.find(text, i, width);
          if (value >= 0) break;
        }
      }
      for (var mask = value < 0 ? _lengths[unit] : 0; mask != 0;) {
        width = mask.bitLength - 1;
        mask &= ~(1 << width);
        if (i + width > len) continue;
        value = _phrases.find(text, i, width);
        if (value >= 0) break;
      }
      final found = value >= 0 ? _phrases : _chars;
      if (value < 0) {
        // 單字映射：補充平面的字（𠮶）佔兩個 UTF-16 單位，整個字一起查。
        width =
            unit >= 0xD800 &&
                unit <= 0xDBFF &&
                i + 1 < len &&
                (text.codeUnitAt(i + 1) & 0xFC00) == 0xDC00
            ? 2
            : 1;
        value = _chars.find(text, i, width);
      }
      if (value >= 0) {
        out ??= StringBuffer();
        if (kept < i) out.write(text.substring(kept, i));
        out.write(found.valueAt(value));
        kept = i + width;
      }
      i += width;
    }
    if (out == null) return text;
    if (kept < len) out.write(text.substring(kept));
    return out.toString();
  }
}

/// 一份 OpenCC 字典檔（一行一筆，`詞\t對應`，對應有多個候選時用空格隔開、取
/// 第一個）的索引：只記每一筆在 [_data] 裡的位置，不把五萬筆各拆成字串。
/// [_data] 是 rootBundle 留著的那一份，字串在 isolate 之間共用，主畫面、內容
/// 轉換與書源 isolate 各自建索引時不必各留一份拆開的字典。
class _DictionaryIndex {
  _DictionaryIndex._(this._data, this._slots);

  /// 兩個碼元以上的詞另外交給 [onPhrase]：開頭字元與詞長。
  factory _DictionaryIndex.parse(
    String data, [
    void Function(int first, int length)? onPhrase,
  ]) {
    var lines = 1;
    for (
      var at = data.indexOf('\n');
      at >= 0;
      at = data.indexOf('\n', at + 1)
    ) {
      lines++;
    }
    var capacity = 16;
    while (capacity < lines * 2) {
      capacity *= 2;
    }
    final index = _DictionaryIndex._(data, Int32List(capacity));
    var start = 0;
    while (start < data.length) {
      var end = data.indexOf('\n', start);
      if (end < 0) end = data.length;
      final tab = data.indexOf('\t', start);
      if (tab > start && tab < end) {
        index._add(start, tab - start);
        if (onPhrase != null && tab - start >= 2) {
          onPhrase(data.codeUnitAt(start), tab - start);
        }
      }
      start = end + 1;
    }
    return index;
  }

  final String _data;

  /// 開放定址的雜湊表：每格是一筆開頭的位置加一，0 是空格。
  final Int32List _slots;

  static int _hash(String text, int from, int length) {
    var hash = length;
    for (var i = from; i < from + length; i++) {
      hash = (hash * 31 + text.codeUnitAt(i)) & 0x3FFFFFFF;
    }
    return hash ^ (hash >> 15);
  }

  void _add(int start, int length) {
    var slot = _hash(_data, start, length) & (_slots.length - 1);
    while (_slots[slot] != 0 &&
        !_matches(_slots[slot] - 1, _data, start, length)) {
      slot = (slot + 1) & (_slots.length - 1);
    }
    _slots[slot] = start + 1;
  }

  bool _matches(int entry, String text, int from, int length) {
    for (var i = 0; i < length; i++) {
      final unit = text.codeUnitAt(from + i);
      // 詞裡不會有定位字元，它是詞和對應的分界。
      if (unit == 0x09 || unit != _data.codeUnitAt(entry + i)) return false;
    }
    return _data.codeUnitAt(entry + length) == 0x09;
  }

  /// [text] 從 [from] 起的 [length] 個碼元在字典裡時，傳回對應的字在 [_data]
  /// 裡的位置；不在時是 -1。
  int find(String text, int from, int length) {
    var slot = _hash(text, from, length) & (_slots.length - 1);
    while (_slots[slot] != 0) {
      final entry = _slots[slot] - 1;
      if (_matches(entry, text, from, length)) return entry + length + 1;
      slot = (slot + 1) & (_slots.length - 1);
    }
    return -1;
  }

  /// [find] 找到的對應：有多個候選時取第一個空格之前的，行尾的空白不算。
  String valueAt(int start) {
    var end = start;
    while (end < _data.length &&
        _data.codeUnitAt(end) != 0x20 &&
        _data.codeUnitAt(end) != 0x0A) {
      end++;
    }
    final value = _data.substring(start, end);
    if (end < _data.length && _data.codeUnitAt(end) == 0x20) {
      final lineEnd = _data.indexOf('\n', end);
      final rest = _data.substring(end, lineEnd < 0 ? null : lineEnd);
      if (rest.trimRight().isNotEmpty) return value;
    }
    return value.trimRight();
  }
}
