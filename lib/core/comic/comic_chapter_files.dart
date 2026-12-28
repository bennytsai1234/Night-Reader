import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZipDirectory, ZipFileHeader;
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../diagnostics/app_log_service.dart';
import '../storage/bounded_zip_archive.dart';
import '../utils/illustration_markers.dart';

/// 一章漫畫裡的一張圖。
class ComicPage {
  const ComicPage({
    required this.name,
    this.width,
    this.height,
    this.readBytes,
  });

  /// 在這一章裡的名稱：圖片資料夾裡的檔名，或 CBZ 裡的路徑；讀圖用它。
  final String name;

  /// 圖的寬高（像素）；讀不出來時是 null，閱讀器先畫固定比例的骨架。
  final int? width;
  final int? height;

  /// 讀取時原檔與解壓資料估計會佔的位元組，還沒下載時未知。
  /// 只用來排讀圖的先後，不影響頁面身分、排版或原本的檔案上限檢查。
  final int? readBytes;

  /// 比一張條漫解碼圖（約 32 MiB）還大的原檔，留到輪到它時才整張讀。
  static bool largeRead(int? bytes) =>
      bytes != null && bytes > 32 * 1024 * 1024;

  /// 高除以寬；不知道寬高時是 null。
  double? get aspectRatio =>
      width == null || height == null ? null : height! / width!;

  @override
  bool operator ==(Object other) =>
      other is ComicPage &&
      other.name == name &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(name, width, height);

  @override
  String toString() => 'ComicPage($name, ${width}x$height)';
}

/// CBZ 裡一張圖的資料在檔案裡的哪一段。
final class ComicArchiveEntry {
  const ComicArchiveEntry({
    required this.offset,
    required this.compressedSize,
    required this.size,
    required this.deflated,
  });

  /// 資料從檔案第幾個位元組開始。
  final int offset;

  /// 檔案裡佔幾個位元組。
  final int compressedSize;

  /// 解開後幾個位元組。
  final int size;

  /// Deflate 壓縮的要先解開；否則是原樣存著（夜讀打包的 CBZ 都是）。
  final bool deflated;

  /// 解壓縮時會同時留著壓縮資料和解開的圖。原樣存著時只讀一份。
  int get readBytes =>
      deflated ? compressedSize + size : math.max(compressedSize, size);
}

/// 檔案的大小與修改時間：開章後檔案換了（重抓這一話、下載完重新打包），
/// 記下的位置就不能用。
final class _FileStamp {
  const _FileStamp(this.length, this.modified);

  final int length;
  final DateTime modified;

  static _FileStamp? of(File file) {
    try {
      final stat = file.statSync();
      if (stat.type != FileSystemEntityType.file) return null;
      return _FileStamp(stat.size, stat.modified);
    } on FileSystemException {
      return null;
    }
  }

  static Future<_FileStamp?> ofAsync(File file) async {
    try {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
      return _FileStamp(stat.size, stat.modified);
    } on FileSystemException {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is _FileStamp &&
      other.length == length &&
      other.modified == modified;

  @override
  int get hashCode => Object.hash(length, modified);
}

/// 打開的一章漫畫（[ComicChapterFiles.open]）：依序的每一張圖，以及讀出
/// 其中一張。
///
/// CBZ 打開時記下每張圖的資料在檔案裡的哪一段，讀圖時直接讀那一段，不再
/// 每張都重新解析整個 ZIP（同 Mihon 的 `ArchiveReader` 一話只開一次）。原樣
/// 存著的（夜讀打包的 CBZ）讀完就是圖；Deflate 壓縮的在另一個 isolate 解開。
/// 檔案的大小或修改時間和打開時不同、或這張沒記到位置（加密、其他壓縮
/// 方式）時，照整個 ZIP 解析讀。
final class ComicChapterContents {
  ComicChapterContents._(
    this.path,
    this.pages,
    this._limits, {
    this._archive,
    this._folderSizes,
  });

  /// 這一章的資料夾或 CBZ。
  final String path;

  /// 依序的每一張圖。
  final List<ComicPage> pages;

  /// CBZ 打開時的檔案狀態與每張圖的位置；資料夾是 null。
  final ({_FileStamp stamp, Map<String, ComicArchiveEntry> entries})? _archive;

  /// 開話時已核對過的散圖長度，檔案換過時才需要重新核對整話。
  final Map<String, int>? _folderSizes;

  /// 這一話的讀取上限（#693）。
  final ArchiveLimit _limits;

  /// 讀出 [name] 這張圖；章節或這張圖不見了時是 null。
  Future<Uint8List?> read(String name) async {
    final archive = _archive;
    if (_folderSizes case final sizes?) {
      final path = this.path;
      final file = File(p.join(path, name));
      final stamp = await _FileStamp.ofAsync(file);
      if (stamp == null) return null;
      if (stamp.length != sizes[name]) {
        final limits = _limits;
        return Isolate.run(
          () => ComicChapterFiles.readPageSync(path, name, limits: limits),
        );
      }
      // 只讀核對過的長度，讀到一半變大也不會多讀。
      return _readRange(file, 0, stamp.length);
    }
    final entry = archive?.entries[name];
    final file = File(path);
    if (entry == null || await _FileStamp.ofAsync(file) != archive!.stamp) {
      return Isolate.run(
        () => ComicChapterFiles._readArchivePage(path, name, limits: _limits),
      );
    }
    if (entry.deflated) {
      final path = this.path;
      return Isolate.run(() => _inflateEntry(path, name, entry, _limits));
    }
    if (entry.compressedSize > _limits.maxEntryBytes) {
      throw _tooLarge(name, _limits);
    }
    return _readRange(file, entry.offset, entry.compressedSize);
  }

  static Future<Uint8List?> _readRange(
    File file,
    int offset,
    int length,
  ) async {
    final RandomAccessFile handle;
    try {
      handle = await file.open();
    } on FileSystemException {
      return null;
    }
    try {
      await handle.setPosition(offset);
      final bytes = await handle.read(length);
      return bytes.length == length ? bytes : null;
    } finally {
      await handle.close();
    }
  }

  /// 在另一個 isolate 裡讀出 Deflate 壓縮的那一段並解開。
  static Uint8List? _inflateEntry(
    String path,
    String name,
    ComicArchiveEntry entry,
    ArchiveLimit limits,
  ) {
    if (entry.compressedSize > limits.maxEntryBytes ||
        entry.size > limits.maxEntryBytes) {
      throw _tooLarge(name, limits);
    }
    final RandomAccessFile handle;
    try {
      handle = File(path).openSync();
    } on FileSystemException {
      return null;
    }
    final Uint8List raw;
    try {
      handle.setPositionSync(entry.offset);
      raw = handle.readSync(entry.compressedSize);
    } finally {
      handle.closeSync();
    }
    if (raw.length != entry.compressedSize) return null;
    final bytes = inflateBounded(raw, limit: limits, name: name);
    return bytes.length == entry.size ? bytes : null;
  }
}

/// 存在手機上的一章漫畫：一個圖片資料夾或一個 CBZ／ZIP 檔（ADR 0052）。
/// 下載中的章節、下載完打包的 CBZ 與本地漫畫都是這兩種，閱讀器只讀它們。
///
/// 照 Mihon 的 `DirectoryPageLoader`、`ArchivePageLoader`：只收圖片檔（看
/// 副檔名，沒有副檔名時看檔頭），依名稱自然排序（`2.jpg` 在 `10.jpg`
/// 前面、不分大小寫）；CBZ 裡的資料夾不分章，裡面的圖照路徑一起排。
/// 讀檔與解壓都在另一個 isolate 做。
abstract final class ComicChapterFiles {
  /// 漫畫的壓縮檔副檔名。
  static const Set<String> archiveExtensions = {'.cbz', '.zip'};

  /// 認得的圖片副檔名（同 Mihon 的 `ImageUtil.ImageType`，加上 BMP）。
  static const Set<String> imageExtensions = {
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.gif',
    '.bmp',
    '.avif',
    '.heif',
    '.heic',
    '.jxl',
  };

  /// CBZ 裡記章節資訊與每張圖寬高的檔（ComicInfo 格式，Mihon 也讀寫它）。
  static const String comicInfoName = 'ComicInfo.xml';

  /// [path] 是不是 CBZ／ZIP 檔（看副檔名）。
  static bool isArchive(String path) =>
      archiveExtensions.contains(p.extension(path).toLowerCase());

  /// 打開這一章：依序的每一張圖與寬高，CBZ 另外記下每張圖在檔案裡的位置，
  /// 之後讀圖（[ComicChapterContents.read]）直接讀那一段。CBZ 有
  /// [comicInfoName] 記著每張的寬高時直接用，否則讀每張圖的檔頭。資料夾或
  /// 檔案不存在時丟出 [FileSystemException]，ZIP 壞掉時丟出
  /// [FormatException]，散圖或解開後的項目超過 [limits] 丟出
  /// [ArchiveLimitException]；不是 ZIP 的檔讀不到任何圖，回傳沒有圖的一章。
  static Future<ComicChapterContents> open(
    String path, {
    ArchiveLimit limits = ArchiveLimits.comic,
  }) => Isolate.run(() => _openSync(path, limits));

  static ComicChapterContents _openSync(String path, ArchiveLimit limits) {
    if (!isArchive(path)) {
      final sizes = _directorySizes(path, limits);
      return ComicChapterContents._(
        path,
        _directoryPages(path, sizes),
        limits,
        folderSizes: sizes,
      );
    }
    final stamp = _FileStamp.of(File(path));
    final (pages, entries) = _archiveIndex(path, limits);
    return ComicChapterContents._(
      path,
      pages,
      limits,
      archive: stamp == null ? null : (stamp: stamp, entries: entries),
    );
  }

  /// 讀出 [path] 這一章的 [name] 這張圖，給已經在背景 isolate 裡的呼叫端；
  /// 章節或這張圖不見了時是 null。閱讀器用 [open]。
  ///
  /// [budget] 傳同一個時，好幾張圖的解開量會一起算（算章指紋用）。
  static Uint8List? readPageSync(
    String path,
    String name, {
    ArchiveLimit limits = ArchiveLimits.comic,
    ArchiveReadBudget? budget,
  }) {
    if (isArchive(path)) {
      return _readArchivePage(path, name, limits: limits, budget: budget);
    }
    return readImageFileSync<Uint8List?>(path, name, limits, budget, (
      handle,
      length,
    ) {
      final bytes = handle.readSync(length);
      return bytes.length == length ? bytes : null;
    });
  }

  /// 這一章依序的每一張圖與寬高，給已經在背景 isolate 裡的呼叫端（規則同
  /// [open]）。
  static List<ComicPage> listPagesSync(
    String path, {
    ArchiveLimit limits = ArchiveLimits.comic,
    ArchiveReadBudget? budget,
  }) => isArchive(path)
      ? _archiveIndex(path, limits, budget).$1
      : _directoryPages(path, _directorySizes(path, limits, budget));

  /// 資料夾的圖和打包時附上的章節資訊，都得符合成品 CBZ 的上限。
  static void checkFolderEntry(
    String path,
    String name,
    int length,
    ArchiveReadBudget budget, {
    int count = 1,
  }) {
    final limits = budget.limit;
    final chapter = p.basename(path);
    if (count > limits.maxEntries) {
      throw ArchiveLimitException('「$chapter」超過 ${limits.maxEntries} 個項目上限');
    }
    if (length > limits.maxEntryBytes) {
      throw ArchiveLimitException(
        '$chapter／$name 上限 ${archiveSizeLabel(limits.maxEntryBytes)}',
      );
    }
    try {
      budget.count((path, name), name, length);
    } on ArchiveLimitException {
      throw ArchiveLimitException(
        '「$chapter」合計超過 ${archiveSizeLabel(limits.maxTotalBytes)} 上限',
      );
    }
  }

  /// 從同一個開啟的檔案檢查大小再讀；算章指紋時可以逐段讀。
  static T? readImageFileSync<T>(
    String path,
    String name,
    ArchiveLimit limits,
    ArchiveReadBudget? budget,
    T Function(RandomAccessFile handle, int length) read,
  ) {
    final file = File(p.join(path, name));
    if (!file.existsSync()) return null;
    final handle = file.openSync();
    try {
      final length = handle.lengthSync();
      if (budget == null) {
        // 單獨讀一張或開話後換過圖，和 CBZ 一樣先核對這一話的現有檔案。
        if (_directorySizes(path, limits)[name] != length) return null;
      } else {
        checkFolderEntry(path, name, length, budget);
      }
      return read(handle, length);
    } finally {
      handle.closeSync();
    }
  }

  static Map<String, int> _directorySizes(
    String path,
    ArchiveLimit limits, [
    ArchiveReadBudget? budget,
  ]) {
    final dir = Directory(path);
    if (!dir.existsSync()) {
      throw FileSystemException('章節資料夾不存在', path);
    }
    final sizes = <String, int>{};
    final total = budget ?? ArchiveReadBudget(limits);
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! File || !isImagePath(entity.path)) continue;
      final name = p.basename(entity.path);
      final length = entity.lengthSync();
      checkFolderEntry(path, name, length, total, count: sizes.length + 1);
      sizes[name] = length;
    }
    return sizes;
  }

  static const _imageHeaderBytes = 64 * 1024;

  /// 只根據檔頭預估尺寸，避免在讀圖的執行緒掃過整份損壞的 JPEG。
  static ({int width, int height})? imageHeaderSize(Uint8List bytes) =>
      ImageSize.ofBytes(
        bytes.length <= _imageHeaderBytes
            ? bytes
            : Uint8List.sublistView(bytes, 0, _imageHeaderBytes),
      );

  static List<ComicPage> _directoryPages(String path, Map<String, int> sizes) {
    final names = sizes.keys.toList()..sort(compareNatural);
    return names.map((name) {
      final file = File(p.join(path, name));
      final bytes = sizes[name]!;
      final head = _headOf(file, bytes: math.min(bytes, _imageHeaderBytes));
      return _pageWithSize(name, _sizeOfBytes(head), bytes);
    }).toList();
  }

  /// CBZ 依序的每一張圖，以及每張圖的資料在檔案裡的哪一段（讀不了那一段的
  /// 不列：加密的、不是「不壓縮」或 Deflate 的）。
  static (List<BoundedZipEntry>, Map<String, ComicArchiveEntry>) _imageEntries(
    String path,
    BoundedZipArchive archive,
  ) {
    final files = archive.files.where(
      (file) => !_isHidden(file.name) && _imageCandidate(file.name),
    );
    final entries = _entriesOf(path, archive.directory, {
      for (final file in files) file.name,
    });
    Uint8List? header(BoundedZipEntry file) =>
        _archiveHeadOf(path, file, entries[file.name]);

    final images = <BoundedZipEntry>[];
    for (final file in files) {
      final name = file.name;
      if (p.extension(name).isNotEmpty || _isImageHeader(header(file))) {
        images.add(file);
      } else {
        entries.remove(name);
      }
    }
    images.sort((a, b) => compareNatural(a.name, b.name));
    return (images, entries);
  }

  /// 改址時若新舊兩份同時存在，逐頁核對解開的長度、CRC 和實際圖檔。
  /// 大圖逐段算摘要，只保留檔頭和讀取順序，不因整理而把整張原圖讀進來。
  static Future<List<Digest>?> verifiedPages(String path) =>
      Isolate.run(() async {
        BoundedZipArchive? archive;
        try {
          archive = BoundedZipArchive.open(path, limits: ArchiveLimits.comic);
          archive.checkExpansion();
          archive.checkDeclaredSize();
          final (images, _) = _imageEntries(path, archive);
          final seen = <String>{};
          for (final file in archive.directory.fileHeaders) {
            if (!seen.add(file.filename)) return null;
          }
          final pages = <Digest>[];
          for (final image in images) {
            final header = BytesBuilder(copy: false);
            final stream = image.verifiedChunks().map((part) {
              final left = _imageHeaderBytes - header.length;
              if (left > 0) {
                header.add(
                  Uint8List.sublistView(part, 0, math.min(left, part.length)),
                );
              }
              return part;
            });
            pages.add(await sha256.bind(stream).single);
            if (_sizeOfBytes(header.takeBytes()) == null) return null;
          }
          return pages.isEmpty ? null : pages;
        } catch (_) {
          // 解不開、讀不全或格式不明，不能把這份當成舊檔的替代品。
          return null;
        } finally {
          archive?.close();
        }
      });

  static (List<ComicPage>, Map<String, ComicArchiveEntry>) _archiveIndex(
    String path,
    ArchiveLimit limits, [
    ArchiveReadBudget? budget,
  ]) => _withArchive(path, limits, budget, (archive) {
    final (images, entries) = _imageEntries(path, archive);
    Uint8List? header(BoundedZipEntry file) =>
        _archiveHeadOf(path, file, entries[file.name]);
    final recorded = _recordedSizes(archive, images.length);
    final pages = <ComicPage>[];
    for (final (i, file) in images.indexed) {
      final bytes = entries[file.name]?.readBytes ?? file.declaredSize;
      // 沒記尺寸的大圖只讀檔頭，量不到的等輪到它時再補上比例。
      final size = recorded?[i] ?? _sizeOfBytes(header(file));
      pages.add(_pageWithSize(file.name, size, bytes));
    }
    return (pages, entries);
  });

  /// [names] 每一張的資料在 [path] 裡的位置。同名的用第一個；
  /// 資料從項目開頭的固定 30 位元組、檔名與附加欄位之後開始，後兩者的長度
  /// 要讀項目開頭才知道（目錄裡記的附加欄位可能和項目開頭的不同）。
  static Map<String, ComicArchiveEntry> _entriesOf(
    String path,
    ZipDirectory directory,
    Set<String> names,
  ) {
    final headers = <String, ZipFileHeader>{};
    for (final header in directory.fileHeaders) {
      final name = header.file?.filename;
      if (name != null && names.contains(name)) {
        headers.putIfAbsent(name, () => header);
      }
    }
    final entries = <String, ComicArchiveEntry>{};
    final handle = File(path).openSync();
    try {
      final length = handle.lengthSync();
      for (final MapEntry(key: name, value: header) in headers.entries) {
        final deflated = switch (header.compressionMethod) {
          0 => false,
          8 => true,
          _ => null,
        };
        final encrypted = (header.generalPurposeBitFlag & 0x1) != 0;
        if (deflated == null || encrypted) continue;
        handle.setPositionSync(header.localHeaderOffset + 26);
        final lengths = handle.readSync(4);
        if (lengths.length < 4) continue;
        final view = ByteData.sublistView(lengths);
        final offset =
            header.localHeaderOffset +
            30 +
            view.getUint16(0, Endian.little) +
            view.getUint16(2, Endian.little);
        if (offset + header.compressedSize > length) continue;
        entries[name] = ComicArchiveEntry(
          offset: offset,
          compressedSize: header.compressedSize,
          size: header.uncompressedSize,
          deflated: deflated,
        );
      }
    } finally {
      handle.closeSync();
    }
    return entries;
  }

  static Uint8List? _readArchivePage(
    String path,
    String name, {
    ArchiveLimit limits = ArchiveLimits.comic,
    ArchiveReadBudget? budget,
  }) {
    if (!File(path).existsSync()) return null;
    return _withArchive(path, limits, budget, (archive) => archive.read(name));
  }

  static T _withArchive<T>(
    String path,
    ArchiveLimit limits,
    ArchiveReadBudget? budget,
    T Function(BoundedZipArchive archive) action,
  ) {
    if (!File(path).existsSync()) {
      throw FileSystemException('章節檔不存在', path);
    }
    final archive = BoundedZipArchive.open(
      path,
      limits: limits,
      budget: budget,
    );
    try {
      archive
        ..checkExpansion()
        ..checkDeclaredSize();
      return action(archive);
    } on ArchiveLimitException catch (error) {
      AppLog.e('漫畫章節解壓縮超過上限: $error', error: error);
      rethrow;
    } finally {
      archive.close();
    }
  }

  /// CBZ 裡 [comicInfoName] 記的每張寬高，依圖的順序；沒有這個檔，或沒記
  /// 齊 [count] 張時是 null（照圖的檔頭重讀，不混用）。
  static List<({int width, int height})>? _recordedSizes(
    BoundedZipArchive archive,
    int count,
  ) {
    final bytes = archive.read(comicInfoName);
    if (bytes == null) return null;
    final XmlDocument document;
    try {
      document = XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
    } on XmlException {
      return null;
    }
    final sizes = List<({int width, int height})?>.filled(count, null);
    for (final page in document.findAllElements('Page')) {
      final index = int.tryParse(page.getAttribute('Image') ?? '');
      final width = int.tryParse(page.getAttribute('ImageWidth') ?? '');
      final height = int.tryParse(page.getAttribute('ImageHeight') ?? '');
      if (index == null || index < 0 || index >= count) continue;
      if (width == null || height == null || width <= 0 || height <= 0) {
        continue;
      }
      sizes[index] = (width: width, height: height);
    }
    if (sizes.any((size) => size == null)) return null;
    return [for (final size in sizes) size!];
  }

  static ComicPage _pageWithSize(
    String name,
    ({int width, int height})? size,
    int readBytes,
  ) => ComicPage(
    name: name,
    width: size?.width,
    height: size?.height,
    readBytes: readBytes,
  );

  static ({int width, int height})? _sizeOfBytes(Uint8List? bytes) =>
      bytes == null ? null : ImageSize.ofBytes(bytes);

  /// macOS 壓縮時夾帶的 `__MACOSX/` 與 `.` 開頭的隱藏檔。
  static bool _isHidden(String name) =>
      name.split('/').any((part) => part.startsWith('.')) ||
      name.startsWith('__MACOSX/');

  /// 手機上的檔 [path] 是不是一張圖：照副檔名，沒有副檔名時看檔頭（同
  /// 列圖時的認法，匯入本地漫畫找章節用）。
  static bool isImagePath(String path) {
    final name = p.basename(path);
    return _imageCandidate(name) &&
        (p.extension(name).isNotEmpty || _isImageHeader(_headOf(File(path))));
  }

  static bool _imageCandidate(String name) {
    if (p.basename(name).startsWith('.')) return false;
    final extension = p.extension(name).toLowerCase();
    return extension.isEmpty || imageExtensions.contains(extension);
  }

  static bool _isImageHeader(Uint8List? bytes) {
    if (bytes == null) return false;
    final head = bytes.length <= _sniffBytes
        ? bytes
        : Uint8List.sublistView(bytes, 0, _sniffBytes);
    return _hasImageMagic(head) || ImageSize.ofBytes(head) != null;
  }

  /// 檔頭是常見圖檔格式的記號（同 Mihon 的 `ImageUtil.findImageType`）：JPEG
  /// 的寬高常在 EXIF 之後、讀進來的這幾十個位元組裡沒有，只看記號。
  static const List<String> _imageBrands = [
    'avif',
    'avis',
    'heic',
    'heix',
    'mif1',
    'msf1',
  ];

  static bool _hasImageMagic(Uint8List b) {
    bool starts(List<int> magic, [int at = 0]) => hasBytesAt(b, magic, at);

    return starts(const [0xFF, 0xD8, 0xFF]) || // JPEG
        starts(const [0x89, 0x50, 0x4E, 0x47]) || // PNG
        starts(const [0x47, 0x49, 0x46, 0x38]) || // GIF
        (starts(const [0x52, 0x49, 0x46, 0x46]) &&
            starts(const [0x57, 0x45, 0x42, 0x50], 8)) || // WebP
        starts(const [0x42, 0x4D]) || // BMP
        (starts(const [0x66, 0x74, 0x79, 0x70], 4) &&
            _imageBrands.any(
              (brand) => starts(brand.codeUnits, 8),
            )) || // AVIF、HEIF
        starts(const [0xFF, 0x0A]) || // JPEG XL
        starts(const [0x00, 0x00, 0x00, 0x0C, 0x4A, 0x58, 0x4C, 0x20]);
  }

  static const int _sniffBytes = 64;

  static Uint8List? _headOf(
    File file, {
    int bytes = _sniffBytes,
    int offset = 0,
  }) {
    RandomAccessFile? handle;
    try {
      handle = file.openSync();
      if (offset != 0) handle.setPositionSync(offset);
      return handle.readSync(bytes);
    } on FileSystemException {
      return null;
    } finally {
      handle?.closeSync();
    }
  }

  /// 大圖只取已經定位的 ZIP 項目開頭，Deflate 只要第一段輸出。其他壓縮
  /// 方式照原本的有界解壓讀取；實際讀圖也照舊檢查整張的大小。
  static Uint8List? _archiveHeadOf(
    String path,
    BoundedZipEntry file,
    ComicArchiveEntry? entry,
  ) {
    if (entry == null || !ComicPage.largeRead(entry.readBytes)) {
      return file.read();
    }
    final head = _headOf(
      File(path),
      offset: entry.offset,
      bytes: math.min(entry.compressedSize, _imageHeaderBytes),
    );
    if (head == null || !entry.deflated) return head;
    final decoder = RawZLibFilter.inflateFilter(raw: true)
      ..process(head, 0, head.length);
    final chunk = decoder.processed();
    return chunk == null ? null : Uint8List.fromList(chunk);
  }

  /// 不分大小寫的自然排序：數字照數值比（`2` 在 `10` 前面），其他照字元比
  /// （同 Mihon 的 `compareToCaseInsensitiveNaturalOrder`）。
  static int compareNatural(String a, String b) {
    final x = a.toLowerCase();
    final y = b.toLowerCase();
    var i = 0;
    var j = 0;
    while (i < x.length && j < y.length) {
      final cx = x.codeUnitAt(i);
      final cy = y.codeUnitAt(j);
      if (_isDigit(cx) && _isDigit(cy)) {
        final startX = i;
        final startY = j;
        while (i < x.length && _isDigit(x.codeUnitAt(i))) {
          i++;
        }
        while (j < y.length && _isDigit(y.codeUnitAt(j))) {
          j++;
        }
        final byValue = _compareDigits(
          x.substring(startX, i),
          y.substring(startY, j),
        );
        if (byValue != 0) return byValue;
        continue;
      }
      if (cx != cy) return cx - cy;
      i++;
      j++;
    }
    final byLength = (x.length - i) - (y.length - j);
    return byLength != 0 ? byLength : a.compareTo(b);
  }

  static bool _isDigit(int unit) => unit >= 0x30 && unit <= 0x39;

  /// 兩串數字照數值比，不轉成整數（頁碼可能長得超過 int）。
  static int _compareDigits(String a, String b) {
    final x = a.replaceFirst(RegExp('^0+(?=.)'), '');
    final y = b.replaceFirst(RegExp('^0+(?=.)'), '');
    if (x.length != y.length) return x.length - y.length;
    return x.compareTo(y);
  }
}

/// [bytes] 從第 [at] 個位元組起是不是 [magic]（認檔頭用）。
bool hasBytesAt(Uint8List bytes, List<int> magic, int at) {
  if (bytes.length < at + magic.length) return false;
  for (var i = 0; i < magic.length; i++) {
    if (bytes[at + i] != magic[i]) return false;
  }
  return true;
}

ArchiveLimitException _tooLarge(String name, ArchiveLimit limits) =>
    ArchiveLimitException(
      '壓縮檔裡的「$name」解開後超過 '
      '${archiveSizeLabel(limits.maxEntryBytes)} 上限',
    );
