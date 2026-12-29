import 'dart:typed_data';

/// XXH64（種子 0）的 16 位十六進位字串：看兩份內容是不是同一份。比 SHA-256
/// 快很多，但擋不住有人刻意做出相同的值，只用在手機自己的資料；下載、匯入
/// 與跨裝置的內容照舊用 SHA-256。
///
/// 演算法：https://github.com/Cyan4973/xxHash/blob/dev/doc/xxhash_spec.md
String xxh64(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final length = bytes.length;
  var i = 0;
  int hash;
  if (length >= 32) {
    var a = _prime1 + _prime2;
    var b = _prime2;
    var c = 0;
    var d = -_prime1;
    for (; i + 32 <= length; i += 32) {
      a = _round(a, data.getUint64(i, Endian.little));
      b = _round(b, data.getUint64(i + 8, Endian.little));
      c = _round(c, data.getUint64(i + 16, Endian.little));
      d = _round(d, data.getUint64(i + 24, Endian.little));
    }
    hash = _rotate(a, 1) + _rotate(b, 7) + _rotate(c, 12) + _rotate(d, 18);
    for (final lane in [a, b, c, d]) {
      hash = (hash ^ _round(0, lane)) * _prime1 + _prime4;
    }
  } else {
    hash = _prime5;
  }
  hash += length;
  for (; i + 8 <= length; i += 8) {
    hash ^= _round(0, data.getUint64(i, Endian.little));
    hash = _rotate(hash, 27) * _prime1 + _prime4;
  }
  if (i + 4 <= length) {
    hash ^= data.getUint32(i, Endian.little) * _prime1;
    hash = _rotate(hash, 23) * _prime2 + _prime3;
    i += 4;
  }
  for (; i < length; i++) {
    hash = _rotate(hash ^ (bytes[i] * _prime5), 11) * _prime1;
  }
  hash = (hash ^ (hash >>> 33)) * _prime2;
  hash = (hash ^ (hash >>> 29)) * _prime3;
  hash ^= hash >>> 32;
  // 整數有正負號，分兩半轉才不會出現負號。
  String half(int value) => value.toRadixString(16).padLeft(8, '0');
  return half(hash >>> 32) + half(hash & 0xFFFFFFFF);
}

const int _prime1 = 0x9E3779B185EBCA87;
const int _prime2 = 0xC2B2AE3D27D4EB4F;
const int _prime3 = 0x165667B19E3779F9;
const int _prime4 = 0x85EBCA77C2B2AE63;
const int _prime5 = 0x27D4EB2F165667C5;

int _rotate(int value, int bits) => (value << bits) | (value >>> (64 - bits));

int _round(int lane, int input) =>
    _rotate(lane + input * _prime2, 31) * _prime1;
