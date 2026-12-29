import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../constant/app_pattern.dart';
import '../database/dao/book_dao.dart';
import '../di/injection.dart';
import '../engine/analyze_url.dart';
import '../engine/web_book/complete_content_fetcher.dart';
import '../engine/web_book/illustration_fetcher.dart';
import '../models/book/book.dart';
import '../models/source/book_source.dart';
import '../models/book/book_chapter.dart';
import '../storage/book_chapter_files.dart';
import '../storage/chapter_file_moves.dart';
import '../utils/illustration_markers.dart';
import 'comic_chapter_files.dart';

/// 網路漫畫一話的下載（ADR 0052），在書源 isolate 裡跑。照檔案型章節的
/// 存法（[BookChapterFiles]）：
///
/// - 下載中放 `chapters/<章節網址雜湊>.part/`：依序的圖片網址記在
///   [pageListName]，抓到的圖存成 `0001.jpg`、`0002.png`…，閱讀器照樣能讀。
/// - 抓齊後打包成 `chapters/<章節網址雜湊>.cbz`（不壓縮，附記著每張寬高的
///   `ComicInfo.xml`），刪掉暫存資料夾。CBZ 在就是下載好了。
abstract final class ComicChapterDownload {
  /// 暫存資料夾裡記圖片網址的檔。
  static const String pageListName = 'pages.json';

  static const String cbzExtension = '.cbz';

  /// [chapter] 的暫存資料夾（不保證存在）。
  static Future<Directory> partialDirFor(Book book, BookChapter chapter) async {
    final dir = await BookChapterFiles.dirFor(book);
    return Directory(
      '${BookChapterFiles.pathFor(dir, chapter, '')}'
      '${BookChapterFiles.partialSuffix}',
    );
  }

  /// [chapter] 下載好的 CBZ；還沒下載好時是 null。
  static Future<File?> cbzFor(Book book, BookChapter chapter) async {
    final file = File(
      BookChapterFiles.pathFor(
        await BookChapterFiles.dirFor(book),
        chapter,
        cbzExtension,
      ),
    );
    File? result = await file.exists() ? file : null;
    if (!getIt.isRegistered<BookDao>() || book.isLocal) return result;
    final moved = ChapterFileMoves(getIt<BookDao>().appDatabase);
    for (final name in await moved.previousNames(book, chapter.url)) {
      final prior = File(p.join(file.parent.path, '$name$cbzExtension'));
      if (await FileSystemEntity.type(prior.path, followLinks: false) ==
          FileSystemEntityType.file) {
        result = await moved.preferred(prior, result);
      }
    }
    return result;
  }

  /// 正文裡依序的圖片網址：`<img src>`，以及整行只有一個網址的行（有些
  /// 漫畫源的正文規則直接回傳一串網址）。
  static List<String> imageUrlsOf(String content) {
    final urls = <String>[];
    for (final line in content.split('\n')) {
      final tags = IllustrationMarkers.sourcesOf(line);
      if (tags.isNotEmpty) {
        urls.addAll(tags);
        continue;
      }
      final bare = line.replaceAll(AppPattern.imgPattern, '').trim();
      if (_urlLine.hasMatch(bare)) urls.add(bare);
    }
    return urls;
  }

  static final RegExp _urlLine = RegExp(r'^https?://\S+$');

  /// 第 [index] 張（從 0 起）在暫存資料夾與 CBZ 裡的檔名。
  static String pageFileName(int index, String extension) =>
      '${(index + 1).toString().padLeft(4, '0')}$extension';

  /// 暫存資料夾裡第 [index] 張的檔案；還沒抓到時是 null。
  static File? pageFileIn(Directory dir, int index) {
    if (!dir.existsSync()) return null;
    final prefix = pageFileName(index, '.');
    for (final entity in dir.listSync(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is File &&
          name.startsWith(prefix) &&
          !name.endsWith(BookChapterFiles.partialSuffix)) {
        return entity;
      }
    }
    return null;
  }

  /// 暫存資料夾裡已經抓到的每一張：第幾張（從 0 起）對到檔案。要看整話時用
  /// 它，只讀一次資料夾；一張一張問 [pageFileIn] 會每張都把資料夾讀一遍。
  static Map<int, File> pageFilesIn(Directory dir) {
    final files = <int, File>{};
    if (!dir.existsSync()) return files;
    for (final entity in dir.listSync(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is! File || name.endsWith(BookChapterFiles.partialSuffix)) {
        continue;
      }
      final index = (int.tryParse(name.split('.').first) ?? 0) - 1;
      if (index >= 0 && name.startsWith(pageFileName(index, '.'))) {
        files.putIfAbsent(index, () => entity);
      }
    }
    return files;
  }

  /// 這一話依序的圖片網址：暫存資料夾記著就用，否則照書源抓正文；
  /// 閱讀與下載共用這份清單。閱讀時由 [opened] 確認還是原來的書。
  static Future<List<String>> pageUrls(
    BookSource source,
    Book book,
    BookChapter chapter, {
    BookRevision? opened,
    bool downloading = false,
    CancelToken? cancelToken,
  }) async {
    final dir = await partialDirFor(book, chapter);
    final list = File(p.join(dir.path, pageListName));
    if (await list.exists()) {
      try {
        final decoded = jsonDecode(await list.readAsString());
        if (decoded is List && decoded.every((url) => url is String)) {
          return decoded.cast<String>();
        }
      } on FormatException {
        // 壞掉的清單重抓。
      }
    }
    final content = await CompleteContentFetcher.fetch(
      source,
      book,
      chapter,
      cancelToken: cancelToken,
    );
    final urls = imageUrlsOf(content);
    if (urls.isEmpty) throw const FormatException('這一話的正文裡沒有圖');
    if (downloading || opened != null) {
      await _writePartial(
        book,
        chapter,
        list,
        utf8.encode(jsonEncode(urls)),
        opened,
      );
    }
    return urls;
  }

  /// 照書源抓一張圖（標頭、Cookie、限流照書源，有 `imageDecode` 先解）。
  /// 網站回的不是圖時丟出 [FormatException]。
  static Future<Uint8List> fetchImage(
    BookSource source,
    Book book,
    String url, {
    CancelToken? cancelToken,
  }) async {
    final fetched = await AnalyzeUrl(
      url,
      source: source,
      ruleData: book,
    ).getByteArray(cancelToken: cancelToken);
    final bytes = IllustrationFetcher.decode(source, book, url, fetched);
    if (bytes == null || ImageSize.ofBytes(bytes) == null) {
      throw FormatException('網站回的不是圖：$url');
    }
    return bytes;
  }

  /// 第 [index] 張：暫存資料夾有就讀，否則照書源抓；[opened] 仍在時存進
  /// 暫存資料夾（書架上的書，下載不用再抓一次）。
  static Future<Uint8List> pageBytes(
    BookSource source,
    Book book,
    BookChapter chapter,
    int index,
    String url, {
    BookRevision? opened,
    CancelToken? cancelToken,
  }) async {
    final dir = await partialDirFor(book, chapter);
    if (pageFileIn(dir, index) case final file?) return file.readAsBytes();
    // 下載剛把這一話打包好、刪了暫存資料夾。
    if (await cbzFor(book, chapter) case final cbz?) {
      final prefix = pageFileName(index, '.');
      final pages = ComicChapterFiles.listPagesSync(cbz.path);
      final name = [
        for (final page in pages)
          if (page.name.startsWith(prefix)) page.name,
      ].firstOrNull;
      if (name != null) {
        final bytes = ComicChapterFiles.readPageSync(cbz.path, name);
        if (bytes != null) return bytes;
      }
    }
    final bytes = await fetchImage(source, book, url, cancelToken: cancelToken);
    if (opened != null) {
      await _writePartial(
        book,
        chapter,
        _imageFile(dir, index, bytes),
        bytes,
        opened,
      );
    }
    return bytes;
  }

  /// 暫存資料夾 [dir] 裡前 [count] 張已經抓到的圖的寬高；還沒抓到是 null。
  /// 只讀檔案，可以在任何 isolate 跑。
  static List<({int width, int height})?> sizesIn(String dir, int count) {
    final files = pageFilesIn(Directory(dir));
    return [
      for (var i = 0; i < count; i++)
        switch (files[i]) {
          final File file => ImageSize.ofFile(file.path),
          null => null,
        },
    ];
  }

  /// 抓齊這一話還沒抓到的圖，打包成 CBZ。已經是 CBZ 就不動。抓不到的圖
  /// 讓整話失敗（下載照重試規則再試），已抓到的留在暫存資料夾。
  static Future<File> download(
    BookSource source,
    Book book,
    BookChapter chapter, {
    CancelToken? cancelToken,
  }) async {
    if (await cbzFor(book, chapter) case final cbz?) return cbz;
    final urls = await pageUrls(
      source,
      book,
      chapter,
      downloading: true,
      cancelToken: cancelToken,
    );
    final dir = await partialDirFor(book, chapter);
    for (var i = 0; i < urls.length; i++) {
      if (pageFileIn(dir, i) != null) continue;
      final bytes = await fetchImage(
        source,
        book,
        urls[i],
        cancelToken: cancelToken,
      );
      await _writePartial(
        book,
        chapter,
        _imageFile(dir, i, bytes),
        bytes,
        null,
      );
    }
    final cbz = await pack(book, chapter, dir, urls.length);
    await dir.delete(recursive: true);
    return cbz;
  }

  /// 暫存資料夾裡的 [count] 張圖打包成這一話的 CBZ。
  static Future<File> pack(
    Book book,
    BookChapter chapter,
    Directory dir,
    int count,
  ) => BookChapterFiles.save(book, chapter, cbzExtension, (partial) async {
    final files = pageFilesIn(dir);
    final pages = <(File, String)>[];
    for (var i = 0; i < count; i++) {
      final file = files[i];
      if (file == null) throw StateError('第 ${i + 1} 張還沒抓到');
      pages.add((file, p.basename(file.path)));
    }
    // 圖本來就壓縮過，不再壓（同 Mihon），讀一張不用解壓整個檔。
    final encoder = ZipFileEncoder()..create(partial.path);
    try {
      for (final (file, name) in pages) {
        final input = InputFileStream(file.path);
        try {
          encoder.addArchiveFile(
            ArchiveFile.stream(name, input)..compression = CompressionType.none,
          );
        } finally {
          input.closeSync();
        }
      }
      encoder.addArchiveFile(
        ArchiveFile.string(
          ComicChapterFiles.comicInfoName,
          comicInfoXml(chapter.title, [
            for (final (file, _) in pages) ImageSize.ofFile(file.path),
          ]),
        ),
      );
    } finally {
      encoder.closeSync();
    }
  });

  /// ComicInfo 格式（Mihon 也讀寫）：章名與每張圖的寬高。
  static String comicInfoXml(
    String title,
    List<({int width, int height})?> sizes,
  ) {
    final buffer = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="utf-8"?>')
      ..writeln('<ComicInfo>')
      ..writeln('  <Title>${_escape(title)}</Title>')
      ..writeln('  <PageCount>${sizes.length}</PageCount>')
      ..writeln('  <Pages>');
    for (var i = 0; i < sizes.length; i++) {
      final size = sizes[i];
      buffer.writeln(
        size == null
            ? '    <Page Image="$i" />'
            : '    <Page Image="$i" ImageWidth="${size.width}" '
                  'ImageHeight="${size.height}" />',
      );
    }
    buffer
      ..writeln('  </Pages>')
      ..writeln('</ComicInfo>');
    return buffer.toString();
  }

  static String _escape(String text) => text
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static File _imageFile(Directory dir, int index, Uint8List bytes) =>
      File(p.join(dir.path, pageFileName(index, extensionOf(bytes))));

  /// 閱讀中的請求可能等到移出、換源、同址重加之後才回來。只在短交易裡
  /// 建資料夾、公布完整檔案，網路和大圖寫入不佔住資料庫。下載任務則由
  /// 下載服務在清除前等它收尾。
  static Future<void> _writePartial(
    Book book,
    BookChapter chapter,
    File target,
    List<int> bytes,
    BookRevision? opened,
  ) async {
    Future<bool> ifCurrent(Future<void> Function() action) async {
      if (opened == null) {
        await action();
        return true;
      }
      final books = getIt<BookDao>();
      return await books.writeIfCurrent(opened, () async {
            final stored = await books.getByUrl(opened.url);
            if (stored == null ||
                !stored.isInBookshelf ||
                stored.origin != book.origin) {
              return false;
            }
            final storedChapter = await books.appDatabase.chapterDao.getByUrl(
              opened.url,
              chapter.url,
            );
            if (storedChapter == null ||
                storedChapter.isLocked ||
                await cbzFor(book, chapter) != null) {
              return false;
            }
            await action();
            return true;
          }) ??
          false;
    }

    if (!await ifCurrent(() => target.parent.create(recursive: true))) return;
    final temp = File(
      '${target.path}.${_nextTempId()}${BookChapterFiles.partialSuffix}',
    );
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await ifCurrent(() => temp.rename(target.path));
    } on FileSystemException {
      // 書移出或已經打包好時，暫存資料夾可能已被另一端刪掉。
      if (!await target.exists() && await ifCurrent(() async {})) rethrow;
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  static int _tempCounter = 0;

  /// 這個 isolate 裡每次都不同的暫存檔名（isolate 之間用雜湊分開）。
  static String _nextTempId() =>
      '${Isolate.current.hashCode}-${DateTime.now().microsecondsSinceEpoch}'
      '-${_tempCounter++}';

  /// 照檔頭認副檔名；認不出來當 JPEG。
  static String extensionOf(Uint8List b) {
    bool starts(List<int> magic, [int at = 0]) => hasBytesAt(b, magic, at);

    if (starts(const [0x89, 0x50, 0x4E, 0x47])) return '.png';
    if (starts(const [0x47, 0x49, 0x46])) return '.gif';
    if (starts(const [0x52, 0x49, 0x46, 0x46]) &&
        starts(const [0x57, 0x45, 0x42, 0x50], 8)) {
      return '.webp';
    }
    if (starts(const [0x42, 0x4D])) return '.bmp';
    return '.jpg';
  }
}
