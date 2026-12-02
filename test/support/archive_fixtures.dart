import 'dart:convert';
import 'dart:typed_data';

/// 測試用：改 ZIP 中央目錄裡某個檔案記的大小或把它標成 symlink。
///
/// 真正的惡意壓縮檔會寫出表頭謊報、symlink 的項目；`archive` 套件打包不出
/// 這兩種，先照正常方式打包再改中央目錄的欄位。
Uint8List patchZipEntry(
  Uint8List bytes,
  String fileName, {
  int? uncompressedSize,
  int? compressedSize,
  bool symlink = false,
}) {
  final data = Uint8List.fromList(bytes);
  final view = ByteData.sublistView(data);
  final offset = _centralOffset(data, view, fileName);
  if (uncompressedSize != null) {
    view.setUint32(offset + 24, uncompressedSize, Endian.little);
  }
  if (compressedSize != null) {
    view.setUint32(offset + 20, compressedSize, Endian.little);
  }
  if (symlink) {
    // version made by：高 byte 3 是 Unix；external attributes 的高 16 位
    // 是檔案類型，0xA000 是 symlink。
    view.setUint16(offset + 4, (3 << 8) | 20, Endian.little);
    view.setUint32(offset + 38, 0xa1ff << 16, Endian.little);
  }
  return data;
}

/// 改本地表頭：加密旗標、data descriptor（大小為 0、實際大小在資料後），
/// 或把本地表頭的大小寫成和中央目錄不同。
Uint8List patchZipLocalEntry(
  Uint8List bytes,
  String fileName, {
  int? compressedSize,
  int? uncompressedSize,
  bool encrypted = false,
  bool dataDescriptor = false,
}) {
  final data = Uint8List.fromList(bytes);
  final view = ByteData.sublistView(data);
  final central = _centralOffset(data, view, fileName);
  final local = view.getUint32(central + 42, Endian.little);
  if (view.getUint32(local, Endian.little) != 0x04034b50) {
    throw StateError('ZIP 本地表頭壞了');
  }
  var flags = view.getUint16(local + 6, Endian.little);
  if (encrypted) flags |= 0x1;
  if (dataDescriptor) flags |= 0x8;
  view.setUint16(local + 6, flags, Endian.little);
  if (encrypted || dataDescriptor) {
    view.setUint16(
      central + 8,
      view.getUint16(central + 8, Endian.little) | flags & 0x9,
      Endian.little,
    );
  }
  if (dataDescriptor) {
    view.setUint32(local + 18, 0, Endian.little);
    view.setUint32(local + 22, 0, Endian.little);
  } else {
    if (compressedSize != null) {
      view.setUint32(local + 18, compressedSize, Endian.little);
    }
    if (uncompressedSize != null) {
      view.setUint32(local + 22, uncompressedSize, Endian.little);
    }
  }
  return data;
}

/// 把 [fileName] 的資料後面插入真的 data descriptor，並把中央目錄往後移。
Uint8List withZipDataDescriptor(Uint8List bytes, String fileName) {
  final data = patchZipLocalEntry(bytes, fileName, dataDescriptor: true);
  final view = ByteData.sublistView(data);
  final central = _centralOffset(data, view, fileName);
  final local = view.getUint32(central + 42, Endian.little);
  final nameLength = view.getUint16(local + 26, Endian.little);
  final extraLength = view.getUint16(local + 28, Endian.little);
  final compressed = view.getUint32(central + 20, Endian.little);
  final uncompressed = view.getUint32(central + 24, Endian.little);
  final crc = view.getUint32(central + 16, Endian.little);
  final dataEnd = local + 30 + nameLength + extraLength + compressed;

  final descriptor = ByteData(16)
    ..setUint32(0, 0x08074b50, Endian.little)
    ..setUint32(4, crc, Endian.little)
    ..setUint32(8, compressed, Endian.little)
    ..setUint32(12, uncompressed, Endian.little);
  final output = BytesBuilder()
    ..add(data.sublist(0, dataEnd))
    ..add(descriptor.buffer.asUint8List())
    ..add(data.sublist(dataEnd));
  final patched = output.takeBytes();
  final patchedView = ByteData.sublistView(patched);
  final eocd = _findEocd(patchedView);
  patchedView.setUint32(
    eocd + 16,
    patchedView.getUint32(eocd + 16, Endian.little) + 16,
    Endian.little,
  );
  return patched;
}

/// 測試用：手寫一個含同名重複項目的 ZIP（`archive` 套件會自動去重）。
Uint8List zipWithDuplicateEntries(String name, List<List<int>> contents) {
  final output = BytesBuilder();
  final nameBytes = utf8.encode(name);
  final localOffsets = <int>[];
  for (final content in contents) {
    localOffsets.add(output.length);
    final local = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 0, Endian.little)
      ..setUint16(8, 0, Endian.little)
      ..setUint32(14, 0, Endian.little)
      ..setUint32(18, content.length, Endian.little)
      ..setUint32(22, content.length, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little)
      ..setUint16(28, 0, Endian.little);
    output
      ..add(local.buffer.asUint8List())
      ..add(nameBytes)
      ..add(content);
  }
  final centralStart = output.length;
  for (var i = 0; i < contents.length; i += 1) {
    final content = contents[i];
    final central = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(8, 0, Endian.little)
      ..setUint16(10, 0, Endian.little)
      ..setUint32(16, 0, Endian.little)
      ..setUint32(20, content.length, Endian.little)
      ..setUint32(24, content.length, Endian.little)
      ..setUint16(28, nameBytes.length, Endian.little)
      ..setUint16(30, 0, Endian.little)
      ..setUint16(32, 0, Endian.little)
      ..setUint16(34, 0, Endian.little)
      ..setUint16(36, 0, Endian.little)
      ..setUint32(38, 0, Endian.little)
      ..setUint32(42, localOffsets[i], Endian.little);
    output
      ..add(central.buffer.asUint8List())
      ..add(nameBytes);
  }
  final centralSize = output.length - centralStart;
  final eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, contents.length, Endian.little)
    ..setUint16(10, contents.length, Endian.little)
    ..setUint32(12, centralSize, Endian.little)
    ..setUint32(16, centralStart, Endian.little)
    ..setUint16(20, 0, Endian.little);
  output.add(eocd.buffer.asUint8List());
  return output.takeBytes();
}

int _centralOffset(Uint8List data, ByteData view, String fileName) {
  final eocd = _findEocd(view);
  final count = view.getUint16(eocd + 10, Endian.little);
  var offset = view.getUint32(eocd + 16, Endian.little);
  for (var i = 0; i < count; i += 1) {
    if (view.getUint32(offset, Endian.little) != 0x02014b50) {
      throw StateError('ZIP 中央目錄壞了');
    }
    final nameLength = view.getUint16(offset + 28, Endian.little);
    final extraLength = view.getUint16(offset + 30, Endian.little);
    final commentLength = view.getUint16(offset + 32, Endian.little);
    final nameStart = offset + 46;
    final name = utf8.decode(
      data.sublist(nameStart, nameStart + nameLength),
      allowMalformed: true,
    );
    if (name == fileName) return offset;
    offset = nameStart + nameLength + extraLength + commentLength;
  }
  throw StateError('ZIP 裡沒有 $fileName');
}

int _findEocd(ByteData view) {
  for (var i = view.lengthInBytes - 22; i >= 0; i -= 1) {
    if (view.getUint32(i, Endian.little) == 0x06054b50) return i;
  }
  throw StateError('找不到 ZIP 的結尾');
}
