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
    if (name == fileName) {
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
