import 'dart:math' as math;
import 'dart:typed_data';

import 'package:night_reader/core/chinese/chinese_utils.dart';

/// 小說開頭幾章的指紋：拿來認出換了書名重發的同一本，讀不回正文。
///
/// 正文只留文字、轉成簡體，每連續 [_gram] 個字算一個雜湊，從中固定挑出約
/// 三十二分之一。挑哪些只看那幾個字本身，不看在第幾章、前面多了幾段，所以
/// 分章不同、夾了廣告、有錯字時，兩邊挑到的大多還是同一批。
class OpeningPrint {
  OpeningPrint._(this._hashes, [this._chapters = const {}]);

  /// 這次比對才用，沒有寫入指紋。判斷重疊的字是否全在同一章。
  final Map<int, int> _chapters;

  /// 由小到大、不重複。
  final Uint32List _hashes;

  /// 只看開頭這麼多字（標點與空白不算）。
  static const int maxLength = 12000;

  /// 最多留幾個雜湊：一個 4 位元組，一本不超過 2 KB。
  static const int maxHashes = 500;

  static const int maxBytes = maxHashes * 4;

  /// 兩份至少要有這麼多相同的雜湊：約一千個不重複的字。
  static const int minShared = 32;

  /// 相同的雜湊至少要佔比較短的那一份的這個比例。
  static const double minOverlap = 0.45;

  static const int _gram = 6;
  static const int _sampleBits = 5;

  int get length => _hashes.length;

  /// 字數夠不夠拿來比。
  bool get isComparable => _hashes.length >= minShared;

  /// 從開頭照順序給的各章正文算。好幾章都出現的句子（廣告、網站公告、抓錯
  /// 時每章都一樣的網頁）認不出是哪一本書，不算在內。
  factory OpeningPrint.of(Iterable<String> chapters) {
    var left = maxLength;
    var count = 0;
    final once = <int, int>{};
    final repeated = <int>{};
    for (final (index, chapter) in chapters.indexed) {
      if (left <= 0) break;
      count++;
      final text = _lettersOf(chapter, left);
      left -= text.length;
      for (final hash in _sampledHashes(text)) {
        if (once.containsKey(hash)) repeated.add(hash);
        once[hash] = index;
      }
    }
    // 照完整的雜湊排，超過上限時兩本書留下的才是同一批。
    once.removeWhere((hash, _) => repeated.contains(hash));
    final kept = once.keys.toList()..sort();
    final locations = {
      for (final hash in kept.take(maxHashes)) hash & 0xFFFFFFFF: once[hash]!,
    };
    final hashes = locations.keys.toList()..sort();
    return OpeningPrint._(
      Uint32List.fromList(hashes),
      count > 1 ? locations : const {},
    );
  }

  /// 資料庫與備份存的樣子；長度不對的當成空的。
  factory OpeningPrint.fromBytes(Uint8List bytes) {
    if (bytes.length % 4 != 0 || bytes.length > maxBytes) {
      return OpeningPrint._(Uint32List(0));
    }
    final data = ByteData.sublistView(bytes);
    final hashes = {
      for (var i = 0; i < bytes.length; i += 4)
        data.getUint32(i, Endian.little),
    }.toList()..sort();
    return OpeningPrint._(Uint32List.fromList(hashes));
  }

  Uint8List toBytes() {
    final data = ByteData(_hashes.length * 4);
    for (var i = 0; i < _hashes.length; i++) {
      data.setUint32(i * 4, _hashes[i], Endian.little);
    }
    return data.buffer.asUint8List();
  }

  /// 兩份有幾個相同的雜湊，佔比較短那一份的多少。
  ({int shared, double overlap}) compare(OpeningPrint other) {
    var i = 0, j = 0, shared = 0;
    while (i < _hashes.length && j < other._hashes.length) {
      final diff = _hashes[i] - other._hashes[j];
      if (diff == 0) shared++;
      if (diff <= 0) i++;
      if (diff >= 0) j++;
    }
    final shorter = math.min(_hashes.length, other._hashes.length);
    return (shared: shared, overlap: shorter == 0 ? 0 : shared / shorter);
  }

  /// 這次的開頭和存下來的 [other] 是不是同一個故事。
  bool matches(OpeningPrint other) {
    final (:shared, :overlap) = compare(other);
    if (shared < minShared || overlap < minOverlap) return false;
    // 不同的書可能共用整章序言、版權頁或廣告。新抓到好幾章時，必須有
    // 跨章的證據。沒分章的單檔、只有整份指紋的舊紀錄仍照整體重疊比。
    if (_chapters.isEmpty) return true;
    int? first;
    for (final hash in other._hashes) {
      final chapter = _chapters[hash];
      if (chapter == null) continue;
      first ??= chapter;
      if (chapter != first) return true;
    }
    return false;
  }

  static final RegExp _tag = RegExp('<[^>]*>');
  static final RegExp _notLetter = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

  /// [text] 開頭最多 [limit] 個字，拿掉插圖標記、標點與空白，英文轉小寫，
  /// 繁體轉簡體。
  static String _lettersOf(String text, int limit) {
    // 標點、空白與標記多佔的長度抓三倍，一整本沒分章的檔案不必全部處理。
    final head = text.length > limit * 3 ? text.substring(0, limit * 3) : text;
    final letters = ChineseUtils.t2s(head.replaceAll(_tag, ''))
        .replaceAll(_notLetter, '')
        .toLowerCase();
    return letters.length > limit ? letters.substring(0, limit) : letters;
  }

  static Set<int> _sampledHashes(String text) {
    final sampled = <int>{};
    for (var i = 0; i + _gram <= text.length; i++) {
      var hash = 0x2545F4914F6CDD1D;
      for (var j = i; j < i + _gram; j++) {
        hash = (hash ^ text.codeUnitAt(j)) * 0x100000001B3;
      }
      hash = (hash ^ (hash >>> 32)) * 0x4CF5AD432745937F;
      hash ^= hash >>> 29;
      // 低位決定挑不挑，存的是中間 32 位，挑中的彼此不會只差在被固定的位。
      if (hash & ((1 << _sampleBits) - 1) == 0) {
        sampled.add((hash >>> _sampleBits) & 0xFFFFFFFFFFFF);
      }
    }
    return sampled;
  }
}
