import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'comic_chapter_download.dart';
import 'comic_chapter_files.dart';
import '../storage/bounded_zip_archive.dart';

/// 匯入時找到的一話：一個 CBZ／ZIP 檔，或一個圖片資料夾。
class LocalComicSource {
  const LocalComicSource({required this.path, required this.title});

  final String path;

  /// 章名：檔名或資料夾名。
  final String title;
}

/// 匯入好的一話：存進本地書資料夾的 CBZ 與它的章指紋。
class LocalComicChapter {
  const LocalComicChapter({required this.fingerprint, required this.title});

  /// 章指紋（[LocalComicLibrary.fingerprintOf]），也是存檔的檔名。
  final String fingerprint;
  final String title;

  /// 這一話在書的資料夾裡的檔名。
  String get fileName => '$fingerprint${LocalComicLibrary.chapterExtension}';
}

/// 本地漫畫（ADR 0052）存在本地書資料夾裡的一個資料夾：每話一個
/// `<章指紋>.cbz`。圖片資料夾匯入時打包成 CBZ；原本就是 CBZ／ZIP 的照原樣
/// 複製。這裡的工作都讀寫檔案，要在背景 isolate 跑。
abstract final class LocalComicLibrary {
  static const String chapterExtension = '.cbz';

  /// [path]（使用者選的作品資料夾，或單一個 CBZ／ZIP）裡的每一話，照名稱
  /// 自然排序（同 Mihon 的本地漫畫）：
  /// - CBZ／ZIP 檔是一話；
  /// - 裡面直接有圖的資料夾是一話；
  /// - 作品資料夾本身直接放圖、沒有子章節時，整個資料夾是一話。
  static List<LocalComicSource> discover(String path) {
    if (FileSystemEntity.isFileSync(path)) {
      return ComicChapterFiles.isArchive(path)
          ? [LocalComicSource(path: path, title: _titleOf(path))]
          : const [];
    }
    final dir = Directory(path);
    if (!dir.existsSync()) return const [];
    final sources = <LocalComicSource>[];
    var looseImages = false;
    for (final entity in dir.listSync(followLinks: false)) {
      final name = p.basename(entity.path);
      if (name.startsWith('.')) continue;
      if (entity is File) {
        if (ComicChapterFiles.isArchive(entity.path)) {
          sources.add(
            LocalComicSource(path: entity.path, title: _titleOf(name)),
          );
        } else if (ComicChapterFiles.isImagePath(entity.path)) {
          looseImages = true;
        }
      } else if (entity is Directory && _hasImages(entity)) {
        sources.add(LocalComicSource(path: entity.path, title: name));
      }
    }
    if (sources.isEmpty && looseImages) {
      return [LocalComicSource(path: path, title: p.basename(path))];
    }
    sources.sort((a, b) => ComicChapterFiles.compareNatural(a.title, b.title));
    return sources;
  }

  /// 一話的章指紋（SHA-256，十六進位）：依序每張圖的內容，不看檔名與
  /// 容器。同一話不管是 CBZ 還是圖片資料夾、哪台手機匯入，算出來都一樣。
  static String fingerprintOf(
    String chapterPath, {
    ArchiveLimit limits = ArchiveLimits.comic,
  }) => _inspect(chapterPath, limits).fingerprint;

  static ({List<ComicPage> pages, String fingerprint}) _inspect(
    String path,
    ArchiveLimit limits,
  ) {
    final archive = ComicChapterFiles.isArchive(path);
    final budget = ArchiveReadBudget(limits);
    final pages = ComicChapterFiles.listPagesSync(
      path,
      limits: limits,
      budget: archive ? budget : null,
    );
    final sink = _DigestSink();
    final hasher = sha256.startChunkedConversion(sink);
    void addLength(int size) =>
        hasher.add((ByteData(8)..setUint64(0, size)).buffer.asUint8List());

    for (final page in pages) {
      if (archive) {
        final bytes = ComicChapterFiles.readPageSync(
          path,
          page.name,
          limits: limits,
          budget: budget,
        );
        if (bytes == null) continue;
        addLength(bytes.length);
        hasher.add(bytes);
      } else {
        // 和 CBZ 一樣先放八個位元組的長度，再逐段送入同一份章指紋。
        ComicChapterFiles.readImageFileSync(path, page.name, limits, budget, (
          file,
          length,
        ) {
          addLength(length);
          var remaining = length;
          while (remaining > 0) {
            final chunk = file.readSync(math.min(remaining, 64 * 1024));
            if (chunk.isEmpty) throw FileSystemException('圖片不完整', page.name);
            hasher.add(chunk);
            remaining -= chunk.length;
          }
        });
      }
    }
    hasher.close();
    return (pages: pages, fingerprint: sink.value.toString());
  }

  /// 把 [source] 存成 [bookDir] 裡的 `<章指紋>.cbz`，傳回存好的那一話；
  /// 沒有圖的傳回 null。同一話已經存過就不再存。
  static LocalComicChapter? store(
    LocalComicSource source,
    String bookDir, {
    ArchiveLimit limits = ArchiveLimits.comic,
  }) {
    final (:pages, :fingerprint) = _inspect(source.path, limits);
    if (pages.isEmpty) return null;
    final chapter = LocalComicChapter(
      fingerprint: fingerprint,
      title: source.title,
    );
    final target = File(p.join(bookDir, chapter.fileName));
    if (target.existsSync()) return chapter;
    Directory(bookDir).createSync(recursive: true);
    final partial = File('${target.path}.part');
    if (FileSystemEntity.isFileSync(source.path)) {
      File(source.path).copySync(partial.path);
    } else {
      try {
        _pack(source, pages, partial, limits);
      } catch (_) {
        if (partial.existsSync()) partial.deleteSync();
        rethrow;
      }
    }
    partial.renameSync(target.path);
    return chapter;
  }

  /// 圖片資料夾打包成不壓縮的 CBZ（圖本來就壓縮過），寬高記進 ComicInfo：
  /// 開這一話時不用把每張圖讀出來量。
  static void _pack(
    LocalComicSource source,
    List<ComicPage> pages,
    File partial,
    ArchiveLimit limits,
  ) {
    final info = ArchiveFile.string(
      ComicChapterFiles.comicInfoName,
      ComicChapterDownload.comicInfoXml(source.title, [
        for (final page in pages)
          if (page.width case final width?)
            if (page.height case final height?)
              (width: width, height: height)
            else
              null
          else
            null,
      ]),
    );
    // 成品還有一個 ComicInfo.xml。用打包時的檔案長度重算，不沿用列圖時的大小。
    final budget = ArchiveReadBudget(limits);
    ComicChapterFiles.checkFolderEntry(
      source.path,
      info.name,
      info.size,
      budget,
      count: pages.length + 1,
    );
    final encoder = ZipFileEncoder()..create(partial.path);
    try {
      for (final page in pages) {
        final input = InputFileStream(p.join(source.path, page.name));
        try {
          ComicChapterFiles.checkFolderEntry(
            source.path,
            page.name,
            input.length,
            budget,
          );
          encoder.addArchiveFile(
            ArchiveFile.stream(page.name, input)
              ..compression = CompressionType.none,
          );
        } finally {
          input.closeSync();
        }
      }
      encoder.addArchiveFile(info);
    } finally {
      encoder.closeSync();
    }
  }

  static String _titleOf(String path) => p.basenameWithoutExtension(path);

  static bool _hasImages(Directory dir) {
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is File && ComicChapterFiles.isImagePath(entity.path)) {
        return true;
      }
    }
    return false;
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? _value;
  Digest get value => _value!;

  @override
  void add(Digest data) => _value = data;

  @override
  void close() {}
}
