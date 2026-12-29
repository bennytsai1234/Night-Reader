import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'xxh64.dart';

/// 手機字型與選檔器共用的 OpenType 資料。字型集合的表格位置是相對於
/// 整個檔案。只交換集合目錄的兩個位置，讓載入器讀到選定的那套。
class FontData {
  FontData._(this.bytes, this.faces, this.digest);

  final Uint8List bytes;
  final List<String> faces;

  /// 內容的指紋：匯入的字型是 SHA-256（字型的識別碼，備份與同步也用它），
  /// 手機字型是較快的 [xxh64]，只在這台手機分辨換了沒有。
  final String digest;

  // 字型要整份交給排版引擎。讀之前先擋下過大的檔案，也容得下中日韓集合。
  static const maxBytes = 64 * 1024 * 1024;

  static Future<FontData> read(
    File file, {
    int index = 0,
    bool ofPhone = false,
  }) => Isolate.run(() {
    final input = file.openSync();
    try {
      final length = input.lengthSync();
      if (length > maxBytes) throw const FormatException('字型檔超過 64 MB');
      return FontData.parse(
        input.readSync(length),
        index: index,
        ofPhone: ofPhone,
      );
    } finally {
      input.closeSync();
    }
  });

  // 引擎遇到無法辨識的檔案不一定會報錯；先核對目錄、必要的表格和長度。
  factory FontData.parse(
    Uint8List bytes, {
    int index = 0,
    bool ofPhone = false,
  }) {
    const invalid = FormatException('字型檔不完整或格式不支援');
    if (bytes.length < 12 || bytes.length > maxBytes) throw invalid;
    final data = ByteData.sublistView(bytes);
    final collection = data.getUint32(0) == 0x74746366; // ttcf
    final count = collection ? data.getUint32(8) : 1;
    if (index < 0 ||
        index >= count ||
        count > 256 ||
        12 + count * 4 > bytes.length) {
      throw invalid;
    }
    final names = <String>[];
    for (var i = 0; i < count; i++) {
      final face = collection ? data.getUint32(12 + 4 * i) : 0;
      if (face + 12 > bytes.length) throw invalid;
      final version = data.getUint32(face);
      if (version != 0x00010000 && version != 0x4f54544f) throw invalid;
      final n = data.getUint16(face + 4);
      if (n > 256 || face + 12 + n * 16 > bytes.length) throw invalid;
      final tables = <String, ByteData>{};
      for (var j = 0; j < n; j++) {
        final record = face + 12 + j * 16;
        final tag = String.fromCharCodes(bytes, record, record + 4);
        final start = data.getUint32(record + 8);
        final length = data.getUint32(record + 12);
        if (start + length > bytes.length) throw invalid;
        if (length > 0) {
          tables[tag] = ByteData.sublistView(bytes, start, start + length);
        }
      }
      final head = tables['head'];
      final maxp = tables['maxp'];
      final cmap = tables['cmap'];
      if (head == null ||
          head.lengthInBytes < 54 ||
          head.getUint32(12) != 0x5f0f3cf5 ||
          maxp == null ||
          maxp.lengthInBytes < 6 ||
          maxp.getUint16(4) == 0 ||
          cmap == null ||
          cmap.lengthInBytes < 12 ||
          cmap.getUint16(2) == 0 ||
          !tables.containsKey('hhea') ||
          !tables.containsKey('hmtx') ||
          !(tables.containsKey('glyf') && tables.containsKey('loca') ||
              tables.containsKey('CFF ') ||
              tables.containsKey('CFF2'))) {
        throw invalid;
      }
      final name = _faceName(tables['name']) ?? '字型 ${i + 1}';
      names.add(names.contains(name) ? '$name (${i + 1})' : name);
    }
    // 和讀檔在同一個背景工作完成，開 App 不必把整個字型再搬一次。
    if (index != 0) selectFace(bytes, index);
    return FontData._(
      bytes,
      names,
      ofPhone ? xxh64(bytes) : sha256.convert(bytes).toString(),
    );
  }

  /// 全名（name ID 4），優先繁中，其次英文。讀不到名字仍可按序號選。
  static String? _faceName(ByteData? table) {
    if (table == null || table.lengthInBytes < 6) return null;
    final count = table.getUint16(2);
    if (6 + count * 12 > table.lengthInBytes) return null;
    String? fallback;
    for (var i = 0; i < count; i++) {
      final record = 6 + i * 12;
      final platform = table.getUint16(record);
      if (platform != 0 && platform != 3 || table.getUint16(record + 6) != 4) {
        continue;
      }
      final locale = table.getUint16(record + 4);
      final length = table.getUint16(record + 8);
      final start = table.getUint16(4) + table.getUint16(record + 10);
      if (length.isOdd ||
          length > 512 ||
          start + length > table.lengthInBytes) {
        continue;
      }
      final name = String.fromCharCodes([
        for (var j = 0; j < length; j += 2) table.getUint16(start + j),
      ]).trim();
      if (name.isEmpty) continue;
      if (locale == 0x0404) return name;
      if (fallback == null || locale == 0x0409) fallback = name;
    }
    return fallback;
  }

  static void selectFace(Uint8List font, int index) {
    final data = ByteData.sublistView(font);
    if (data.getUint32(0) != 0x74746366) throw ArgumentError('不是字型集合');
    RangeError.checkValidIndex(index, null, 'index', data.getUint32(8));
    final first = data.getUint32(12);
    data.setUint32(12, data.getUint32(12 + 4 * index));
    data.setUint32(12 + 4 * index, first);
  }

  /// 只有匯入時選了集合中別套字，才需要更換第一套並重新識別內容。
  Future<FontData> withFace(int index) => index == 0
      ? Future.value(this)
      : Isolate.run(() => FontData.parse(bytes, index: index));
}
