import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart'
    show
        BZip2Decoder,
        getCrc32,
        InputFileStream,
        InputStream,
        OutputMemoryStream,
        ZipDirectory,
        ZipFileHeader;

/// 解開壓縮檔可以用的上限。
///
/// 數字取實測最大值的約十倍（#693）：
/// - EPUB：1000 章 30 KB 加 100 張 3 MiB 圖，解開 386 MiB → 4 GiB；
/// - CBZ：200 張 1 MiB 的圖，解開 200 MiB → 2 GiB；
/// - 備份：3000 章 8 KB 正文，單一檔 67 MiB → 單檔 128 MiB、整包 700 MiB。
///
/// 另外看暴增比例：實測最大的是備份 10.9 倍，取一百倍；解開後是原檔幾百倍
/// 的壓縮炸彈（issue 的量級）會擋下來。
final class ArchiveLimit {
  const ArchiveLimit({
    required this.maxTotalBytes,
    required this.maxEntryBytes,
    this.maxExpansionRatio = 100,
    this.maxEntries = 50000,
  });

  /// 整個壓縮檔解開後的總量上限。
  final int maxTotalBytes;

  /// 單一項目解開後的上限。
  final int maxEntryBytes;

  /// 解開後最多是原檔大小的幾倍。
  final int maxExpansionRatio;

  /// 目錄裡最多幾個項目（含資料夾；實測 EPUB 約 1100、CBZ 200、備份
  /// 3000，取約十倍）。
  final int maxEntries;
}

/// 各處壓縮檔的上限。
abstract final class ArchiveLimits {
  /// EPUB（[ArchiveLimit.maxTotalBytes] 4 GiB、單一檔案 128 MiB）。
  static const ArchiveLimit epub = ArchiveLimit(
    maxTotalBytes: 4 * 1024 * 1024 * 1024,
    maxEntryBytes: 128 * 1024 * 1024,
  );

  /// 漫畫的 CBZ／ZIP（總量 2 GiB、單一張圖 128 MiB）。
  static const ArchiveLimit comic = ArchiveLimit(
    maxTotalBytes: 2 * 1024 * 1024 * 1024,
    maxEntryBytes: 128 * 1024 * 1024,
  );

  /// 備份 ZIP（整包 700 MiB、單一檔案 128 MiB）。
  static const ArchiveLimit backup = ArchiveLimit(
    maxTotalBytes: 700 * 1024 * 1024,
    maxEntryBytes: 128 * 1024 * 1024,
  );
}

/// 壓縮檔解開後超過 [ArchiveLimit]。
///
/// [message] 是給讀者看的原因，呼叫端照現有的失敗畫面顯示、記日誌。
final class ArchiveLimitException implements Exception {
  const ArchiveLimitException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 同一次工作（例如算一話的章指紋）跨好幾次解壓縮累計解開了多少。
///
/// 同一個項目只算一次：讀第二次不會讓總量多一倍。項目用它在 ZIP 裡的
/// 位置認，不看檔名：同名項目各自解壓時各算一次，不能靠同名繞過總量。
///
/// 工作分成好幾個 isolate 跑時，把前一個的 [bytes] 與 [countedEntries]
/// 帶進下一個，接著算同一次工作。
final class ArchiveReadBudget {
  ArchiveReadBudget(
    this.limit, {
    int usedBytes = 0,
    Iterable<Object> countedEntries = const [],
  }) : _bytes = usedBytes,
       _counted = {...countedEntries};

  final ArchiveLimit limit;
  final Set<Object> _counted;
  int _bytes;

  /// 目前總共解開多少位元組。
  int get bytes => _bytes;

  /// 已經算過的項目，交給下一個 isolate 接著算。
  Set<Object> get countedEntries => Set.unmodifiable(_counted);

  void count(Object entryKey, String name, int bytes) {
    if (!_counted.add(entryKey)) return;
    final total = _bytes + bytes;
    if (total > limit.maxTotalBytes) {
      _counted.remove(entryKey);
      throw ArchiveLimitException(
        '壓縮檔解開後超過 ${archiveSizeLabel(limit.maxTotalBytes)} 上限'
        '（${_shortName(name)}）',
      );
    }
    _bytes = total;
  }
}

/// 把一段 raw deflate 解開，最多 [ArchiveLimit.maxEntryBytes]。[raw] 為
/// false 時是帶 zlib 或 gzip 標頭的（規則 JS 的 `Inflater`、`GZIPInputStream`）。
///
/// 邊解邊數，不用表頭寫的大小預配記憶體：表頭謊報時照實際解開的量擋。
Uint8List inflateBounded(
  List<int> data, {
  required ArchiveLimit limit,
  String? name,
  bool raw = true,
}) {
  final sink = _BoundedSink(
    limit.maxEntryBytes,
    () => ArchiveLimitException(
      '壓縮檔裡的${name == null ? '項目' : '「${_shortName(name)}」'}'
      '解開後超過 ${archiveSizeLabel(limit.maxEntryBytes)} 上限',
    ),
  );
  try {
    final decoder = ZLibCodec(raw: raw).decoder.startChunkedConversion(sink);
    decoder
      ..add(data)
      ..close();
  } on ArchiveLimitException {
    rethrow;
  } catch (error) {
    throw FormatException('ZIP 項目解不開：$error', name);
  }
  return sink.takeBytes();
}

/// 從檔案一段一段讀壓縮資料解開；不會先把整份壓縮資料讀進記憶體。
Uint8List _inflateStream(
  InputStream stream, {
  required int compressedSize,
  required ArchiveLimit limit,
  required String name,
}) {
  final sink = _BoundedSink(
    limit.maxEntryBytes,
    () => ArchiveLimitException(
      '壓縮檔裡的「${_shortName(name)}」解開後超過 '
      '${archiveSizeLabel(limit.maxEntryBytes)} 上限',
    ),
  );
  var read = 0;
  try {
    stream.setPosition(0);
    final decoder = ZLibCodec(raw: true).decoder.startChunkedConversion(sink);
    while (!stream.isEOS) {
      final chunk = stream.readBytes(64 * 1024);
      read += chunk.length;
      if (read > compressedSize) {
        throw FormatException('ZIP 項目資料比目錄記的多', name);
      }
      decoder.add(chunk.toUint8List());
    }
    if (read != compressedSize) {
      throw FormatException('ZIP 項目資料不完整', name);
    }
    decoder.close();
  } on ArchiveLimitException {
    rethrow;
  } on FormatException {
    rethrow;
  } catch (error) {
    throw FormatException('ZIP 項目解不開：$error', name);
  }
  return sink.takeBytes();
}

/// ZIP 結尾記錄裡宣告的項目數。先看它，才不會為了擋十萬項而先把十萬項
/// 的中央目錄讀進來。
int _declaredEntryCount(String path, int fileLength) {
  if (fileLength < 22) return 0;
  final tailLength = fileLength < 22 + 0xffff ? fileLength : 22 + 0xffff;
  RandomAccessFile? handle;
  try {
    handle = File(path).openSync();
    handle.setPositionSync(fileLength - tailLength);
    final bytes = handle.readSync(tailLength);
    final view = ByteData.sublistView(bytes);
    var eocd = -1;
    for (var i = bytes.length - 22; i >= 0; i -= 1) {
      if (view.getUint32(i, Endian.little) == 0x06054b50) {
        eocd = i;
        break;
      }
    }
    if (eocd < 0) return 0;
    final count = view.getUint16(eocd + 10, Endian.little);
    if (count != 0xffff) return count;
    // Zip64：結尾記錄前 20 位元組是 locator，指到 Zip64 結尾記錄，項目數
    // 在它的第 32 位元組（8 位元組）。
    if (eocd < 20) return count;
    final locator = eocd - 20;
    if (view.getUint32(locator, Endian.little) != 0x07064b50) return count;
    final zip64Offset = view.getUint64(locator + 8, Endian.little);
    handle.setPositionSync(zip64Offset);
    final zip64 = handle.readSync(56);
    if (zip64.length < 56) return count;
    final zip64View = ByteData.sublistView(zip64);
    if (zip64View.getUint32(0, Endian.little) != 0x06064b50) return count;
    return zip64View.getUint64(32, Endian.little);
  } catch (_) {
    return 0;
  } finally {
    handle?.closeSync();
  }
}

/// 只讀 ZIP 目錄、要哪個項目才解哪個的壓縮檔。
///
/// 不用 `ZipDecoder().decodeStream`：它會在遇到 symlink 時先把那個項目整份
/// 解開，`ArchiveFile.readBytes` 也會把解開的內容留在記憶體；這裡用
/// [ZipDirectory] 加 [ZLibCodec] 分塊計數，symlink 直接跳過。
final class BoundedZipArchive {
  BoundedZipArchive._(
    this._path,
    this._input,
    this._directory,
    this.limits,
    this._budget,
    this._archiveLength,
  ) {
    for (final header in _directory.fileHeaders) {
      if (_isDirectory(header) || _isSymbolicLink(header)) continue;
      final name = header.filename;
      if (name.isEmpty) continue;
      final entry = BoundedZipEntry._(this, header);
      _declared.add(entry);
      // 同名項目照 `Archive` 的用法取最後一個；其餘不列、也不解開，但
      // 宣告的總量照樣算（同名不能繞過總量）。
      _byName[name] = entry;
      _byLowerName[name.toLowerCase()] = entry;
    }
    files = List.unmodifiable(_byName.values);
  }

  static BoundedZipArchive open(
    String path, {
    required ArchiveLimit limits,
    ArchiveReadBudget? budget,
  }) {
    final file = File(path);
    final length = file.lengthSync();
    final declared = _declaredEntryCount(path, length);
    if (declared > limits.maxEntries) {
      throw ArchiveLimitException(
        '壓縮檔裡的項目超過 ${limits.maxEntries} 個上限（宣告 $declared 個）',
      );
    }
    final input = InputFileStream(path);
    final directory = ZipDirectory();
    try {
      directory.read(input);
    } on FileSystemException {
      input.closeSync();
      rethrow;
    } catch (error) {
      input.closeSync();
      throw FormatException('不是 ZIP 檔：$error', path);
    }
    if (directory.fileHeaders.length > limits.maxEntries) {
      input.closeSync();
      throw ArchiveLimitException(
        '壓縮檔裡的項目超過 ${limits.maxEntries} 個上限'
        '（${directory.fileHeaders.length} 個）',
      );
    }
    return BoundedZipArchive._(
      path,
      input,
      directory,
      limits,
      budget ?? ArchiveReadBudget(limits),
      length,
    );
  }

  final String _path;
  final InputFileStream _input;
  final ZipDirectory _directory;
  final ArchiveLimit limits;
  final ArchiveReadBudget _budget;
  final int _archiveLength;

  /// 目錄裡的每個檔案（含同名重複的），照目錄記的大小先做總量與比例檢查。
  final List<BoundedZipEntry> _declared = [];
  final Map<String, BoundedZipEntry> _byName = {};
  final Map<String, BoundedZipEntry> _byLowerName = {};

  /// 目錄裡的檔案（不含資料夾與 symlink），同名的取最後一個。
  late final List<BoundedZipEntry> files;

  /// ZIP 目錄，給需要項目在檔案裡的位置的呼叫端（CBZ 直接讀某一段）。
  ZipDirectory get directory => _directory;

  BoundedZipEntry? entry(String name) =>
      _byName[name] ?? _byLowerName[name.toLowerCase()];

  bool contains(String name) => entry(name) != null;

  /// 讀出 [name]；沒有這個項目時是 null。
  ///
  /// 解開後超過上限丟出 [ArchiveLimitException]，資料壞掉丟出
  /// [FormatException]。
  Uint8List? read(String name) => entry(name)?.read();

  /// 照目錄記的大小先擋：單一項目超過上限、加起來超過總量就丟出
  /// [ArchiveLimitException]。表頭可能謊報，實際解開時 [read] 會再照實際
  /// 大小擋一次。
  void checkDeclaredSize() {
    var total = 0;
    for (final entry in _declared) {
      final size = entry.declaredSize;
      if (size > limits.maxEntryBytes) {
        throw ArchiveLimitException(
          '壓縮檔裡的「${_shortName(entry.name)}」解開後超過 '
          '${archiveSizeLabel(limits.maxEntryBytes)} 上限',
        );
      }
      total += size;
      if (total > limits.maxTotalBytes) {
        throw ArchiveLimitException(
          '壓縮檔解開後超過 ${archiveSizeLabel(limits.maxTotalBytes)} 上限',
        );
      }
    }
  }

  /// 只看宣告的總量，不管單一項目（備份要讓單檔超過只失敗那一個）。
  void checkDeclaredTotal() {
    var total = 0;
    for (final entry in _declared) {
      total += entry.declaredSize;
      if (total > limits.maxTotalBytes) {
        throw ArchiveLimitException(
          '壓縮檔解開後超過 ${archiveSizeLabel(limits.maxTotalBytes)} 上限',
        );
      }
    }
  }

  /// 照目錄記的大小看暴增比例；表頭謊報小的時候擋不到，實際解開時
  /// [read] 仍會擋單一項目與總量。
  void checkExpansion() {
    var total = 0;
    for (final entry in _declared) {
      total += entry.declaredSize;
    }
    final allowed = _archiveLength * limits.maxExpansionRatio;
    if (total > allowed) {
      final ratio = _archiveLength <= 0 ? total : total / _archiveLength;
      throw ArchiveLimitException(
        '壓縮檔解開後是原檔大小的 ${ratio.toStringAsFixed(1)} 倍，'
        '超過 ${limits.maxExpansionRatio} 倍上限',
      );
    }
  }

  void close() => _input.closeSync();

  Uint8List _read(BoundedZipEntry entry) {
    final header = entry._header;
    final name = entry.name;
    if (header.generalPurposeBitFlag & 0x1 != 0) {
      throw FormatException('加密的檔案讀不出來', name);
    }
    final file = header.file;
    if (file == null) throw FormatException('ZIP 項目讀不出來', name);
    final method = header.compressionMethod;
    final Uint8List bytes;
    if (method == 0) {
      if (header.compressedSize > limits.maxEntryBytes) {
        throw ArchiveLimitException(
          '壓縮檔裡的「${_shortName(name)}」解開後超過 '
          '${archiveSizeLabel(limits.maxEntryBytes)} 上限',
        );
      }
      final rawStream = file.getStream(decompress: false)..setPosition(0);
      final raw = rawStream.toUint8List();
      if (raw.length != header.compressedSize) {
        throw FormatException('ZIP 項目資料不完整', name);
      }
      bytes = raw;
    } else if (method == 8) {
      final stream = file.getStream(decompress: false);
      bytes = _inflateStream(
        stream,
        compressedSize: header.compressedSize,
        limit: limits,
        name: name,
      );
    } else if (method == 12) {
      final output = _BoundedOutputStream(
        limits.maxEntryBytes,
        () => ArchiveLimitException(
          '壓縮檔裡的「${_shortName(name)}」解開後超過 '
          '${archiveSizeLabel(limits.maxEntryBytes)} 上限',
        ),
      );
      final stream = file.getStream(decompress: false)..setPosition(0);
      try {
        if (!BZip2Decoder().decodeStream(stream, output)) {
          throw FormatException('ZIP 項目解不開', name);
        }
      } on ArchiveLimitException {
        rethrow;
      } catch (error) {
        throw FormatException('ZIP 項目解不開：$error', name);
      }
      bytes = output.getBytes();
    } else {
      throw FormatException('不支援的 ZIP 壓縮方式（$method）', name);
    }
    if (bytes.length > limits.maxEntryBytes) {
      throw ArchiveLimitException(
        '壓縮檔裡的「${_shortName(name)}」解開後超過 '
        '${archiveSizeLabel(limits.maxEntryBytes)} 上限',
      );
    }
    _budget.count((_path, header.localHeaderOffset), name, bytes.length);
    return bytes;
  }

  static bool _isDirectory(ZipFileHeader header) =>
      header.filename.endsWith('/') || header.filename.endsWith(r'\');

  /// Unix 做的 ZIP 才記檔案類型；`0xA000` 是 symlink。symlink 的內容是
  /// 連結目標，不是檔案，跳過才不會跟著解開它指到的大檔。
  static bool _isSymbolicLink(ZipFileHeader header) =>
      header.versionMadeBy >> 8 == 3 &&
      (header.externalFileAttributes >> 16 & 0xf000) == 0xa000;
}

/// [BoundedZipArchive.files] 裡的一個檔案。
final class BoundedZipEntry {
  BoundedZipEntry._(this._archive, this._header);

  final BoundedZipArchive _archive;
  final ZipFileHeader _header;

  String get name => _header.filename;

  /// 目錄裡記的解開後大小（可能是假的）。
  int get declaredSize => _header.uncompressedSize;

  /// 舊備份曾把整個書架的正文放在一個項目。只給能逐筆切開、每筆另查
  /// 單項上限的讀取端用。先保留整包額度，實際輸出超過宣告時立刻中止；
  /// 全部讀完並核對長度與 CRC 後，呼叫端才能採用任何一筆。
  Stream<Uint8List> verifiedRecordStream() async* {
    final file = _header.file;
    if (file == null ||
        _header.generalPurposeBitFlag & 1 != 0 ||
        !const {0, 8}.contains(_header.compressionMethod)) {
      throw FormatException('無法分段讀取 ZIP 項目', name);
    }
    _archive.checkDeclaredTotal();
    _archive.checkExpansion();
    _archive._budget.count(
      (_archive._path, _header.localHeaderOffset),
      name,
      declaredSize,
    );

    Stream<List<int>> raw() async* {
      final input = file.getStream(decompress: false)..setPosition(0);
      var read = 0;
      while (!input.isEOS) {
        final part = input.readBytes(64 * 1024).toUint8List();
        read += part.length;
        if (part.isEmpty || read > _header.compressedSize) {
          throw FormatException('ZIP 項目資料長度不符', name);
        }
        yield part;
      }
      if (read != _header.compressedSize) {
        throw FormatException('ZIP 項目資料不完整', name);
      }
    }

    final stream = _header.compressionMethod == 0
        ? raw()
        : ZLibCodec(raw: true).decoder.bind(raw());
    var length = 0;
    var crc = 0;
    await for (final part in stream) {
      length += part.length;
      if (length > declaredSize) {
        throw FormatException('ZIP 項目超過宣告大小', name);
      }
      crc = getCrc32(part, crc);
      yield part is Uint8List ? part : Uint8List.fromList(part);
    }
    if (length != declaredSize || crc != _header.crc32) {
      throw FormatException('ZIP 項目內容與目錄不符', name);
    }
  }

  /// 解開這一個；上限見 [BoundedZipArchive.read]。
  Uint8List read({bool verify = false}) {
    final bytes = _archive._read(this);
    if (verify &&
        (bytes.length != declaredSize || getCrc32(bytes) != _header.crc32)) {
      throw FormatException('ZIP 項目內容與目錄不符', name);
    }
    return bytes;
  }
}

/// bzip2 解碼器的輸出：邊寫邊數，超過上限就丟 [ArchiveLimitException]。
final class _BoundedOutputStream extends OutputMemoryStream {
  _BoundedOutputStream(this._maxBytes, this._tooLarge);

  final int _maxBytes;
  final ArchiveLimitException Function() _tooLarge;

  @override
  void writeByte(int value) {
    if (length + 1 > _maxBytes) throw _tooLarge();
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final count = length ?? bytes.length;
    if (this.length + count > _maxBytes) throw _tooLarge();
    super.writeBytes(bytes, length: length);
  }
}

/// 邊收邊數的 sink：超過上限就丟 [ArchiveLimitException]，不把整份炸彈
/// 收進記憶體。
final class _BoundedSink implements Sink<List<int>> {
  _BoundedSink(this._maxBytes, this._tooLarge);

  final int _maxBytes;
  final ArchiveLimitException Function() _tooLarge;
  final BytesBuilder _bytes = BytesBuilder(copy: false);
  int _length = 0;

  @override
  void add(List<int> chunk) {
    _length += chunk.length;
    if (_length > _maxBytes) throw _tooLarge();
    _bytes.add(chunk);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _bytes.takeBytes();
}

String archiveSizeLabel(int bytes) {
  if (bytes >= 1 << 30 && bytes % (1 << 30) == 0) {
    return '${bytes >> 30} GiB';
  }
  if (bytes >= 1 << 20) {
    return '${(bytes / (1 << 20)).toStringAsFixed(0)} MiB';
  }
  return '$bytes 位元組';
}

String _shortName(String name) {
  const maxLength = 80;
  return name.length <= maxLength ? name : '${name.substring(0, maxLength)}…';
}
