import 'dart:io' show ZLibDecoder;
import 'dart:math' show min;
import 'dart:typed_data';

/// 解開 [bytes]：[raw] 時是沒有標頭的 deflate（zip 裡的檔、`Inflater` 的
/// nowrap），不然是 zlib 或 gzip（標頭 [ZLibDecoder] 自己認得）。照實際解出
/// 的量算，解出超過 [limit] 就停下、傳回 null：壓縮檔頭寫的大小可以造假，
/// 一小段能解出幾百 MB，一次解完再看就來不及了。
Uint8List? inflateCapped(
  List<int> bytes, {
  required bool raw,
  required int limit,
}) {
  final out = _CappedBytes(limit);
  try {
    final input = ZLibDecoder(raw: raw).startChunkedConversion(out);
    const step = 16 * 1024;
    for (var start = 0; start < bytes.length; start += step) {
      input.add(bytes.sublist(start, min(start + step, bytes.length)));
    }
    input.close();
  } on _TooLarge {
    return null;
  }
  return out.bytes;
}

/// 收解出來的位元組，超過 [limit] 就丟出 [_TooLarge]。
final class _CappedBytes implements Sink<List<int>> {
  _CappedBytes(this.limit);

  final int limit;
  final BytesBuilder _builder = BytesBuilder(copy: false);

  Uint8List get bytes => _builder.takeBytes();

  @override
  void add(List<int> chunk) {
    _builder.add(chunk);
    if (_builder.length > limit) throw const _TooLarge();
  }

  @override
  void close() {}
}

final class _TooLarge implements Exception {
  const _TooLarge();
}
