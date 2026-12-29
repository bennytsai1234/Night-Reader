import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/local_book/epub_chapter_writer.dart';
import 'package:night_reader/core/local_book/local_book_formats.dart';
import 'package:night_reader/core/local_book/txt_parser.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/storage/bounded_zip_archive.dart';
import 'package:night_reader/core/utils/encoding_detect.dart';

class EpubBookInfo {
  const EpubBookInfo({
    required this.title,
    required this.author,
    required this.chapters,
    this.intro,
    this.cover,
    this.coverExtension,
  });

  final String? title;
  final String? author;

  /// 書裡寫的簡介（OPF 的第一個 `description`，是 HTML 時只取文字）。
  final String? intro;

  /// 每章在轉好的純文字檔裡的位元組範圍，和 TXT 的章節一樣讀。
  final List<LocalChapterRange> chapters;
  final Uint8List? cover;

  /// 封面檔的副檔名，含點（`.jpg`）。
  final String? coverExtension;
}

/// 取 EPUB 的文字與插圖：插圖在字的位置留 `<img src="EPUB 裡的路徑">`
/// 標記、圖抽到這本書的插圖資料夾（ADR 0050），封面另外交給書架。
class EpubParser {
  EpubParser._();

  /// 轉檔的版本：轉法改了（例如開始留插圖、標出分卷）就加一，舊的文字檔
  /// 重轉。
  static const int textVersion = 3;

  /// 轉好的文字檔旁邊記章節範圍與 [textVersion] 的檔案。閱讀器開書時拿它
  /// 對資料庫裡的章節（[LocalBookService.currentEpubChapters]）：不管在哪裡
  /// 重轉過，位元組範圍都對得上。
  static String chaptersPathFor(String textPath) =>
      p.join(p.dirname(textPath), 'epub-chapters.json');

  /// [textPath] 這次轉檔記下的章節範圍；沒有、版本不對或壞了時回傳 null。
  static List<LocalChapterRange>? readChapters(String textPath) =>
      readChapterRanges(chaptersPathFor(textPath), textVersion);

  /// [epubPath] 書裡寫的書名；沒寫或讀不出來時是 null。
  static Future<String?> readTitle(
    String epubPath, {
    ArchiveLimit limits = ArchiveLimits.epub,
  }) => Isolate.run(() {
    try {
      return _withArchive(
        epubPath,
        limits,
        (archive) => _Package.read(archive).title,
      );
    } on EpubFormatException {
      return null;
    }
  });

  /// 在另一個 isolate 把 [epubPath] 轉成一段一行的 UTF-8 純文字寫到
  /// [textPath]，回傳書名、作者、封面與章節。
  ///
  /// 章節照書內目錄分；底下還有條目的是分卷（同 Legado）。沒有文字的章節
  /// （只有圖片的封面頁、和下一章指向同一處的卷名）不列，分卷例外：沒有字
  /// 時只寫卷名，和 TXT 只有一行卷名的分卷一樣。目錄太粗、一章超過
  /// [TxtParser.maxChapterChars] 字時（由 TXT 轉成的 EPUB 常只有「封面」
  /// 一條），那一章照 TXT 的章名規則再切。
  static Future<EpubBookInfo> convert(
    String epubPath,
    String textPath, {
    ArchiveLimit limits = ArchiveLimits.epub,
  }) => Isolate.run(
    () => _withArchive(
      epubPath,
      limits,
      (archive) => _convert(archive, textPath),
    ),
  );
}

const _brokenMessage = 'EPUB 檔案損壞或格式不對';

/// 壓縮檔或 XML 壞掉（兩者都是 [FormatException]）換成給使用者看的說法；
/// 解開後超過上限另外講原因（#693）。
T _withArchive<T>(
  String path,
  ArchiveLimit limits,
  T Function(_Archive archive) action,
) {
  BoundedZipArchive? archive;
  try {
    // 先接住再檢查：檢查沒過時 finally 才關得到檔。
    archive = BoundedZipArchive.open(path, limits: limits);
    archive
      ..checkExpansion()
      ..checkDeclaredSize();
    return action(_Archive(archive));
  } on ArchiveLimitException catch (error) {
    throw EpubFormatException('EPUB 解開後超過上限：${error.message}');
  } on FormatException {
    throw EpubFormatException(_brokenMessage);
  } finally {
    archive?.close();
  }
}

EpubBookInfo _convert(_Archive archive, String textPath) {
  final package = _Package.read(archive);
  final text = _EpubText(archive, package);
  final List<LocalChapterRange> chapters;
  final temp = _createTemp(textPath);
  try {
    final writer = EpubChapterWriter(temp);
    try {
      for (final range in _chapterRanges(package)) {
        final title = text.readRange(range, writer.add);
        writer.finishRange(title, isVolume: range.isVolume);
      }
      chapters = writer.finishBook();
    } finally {
      writer.close();
    }
    _extractImages(archive, text.images, textPath);
    temp.renameSync(textPath);
  } catch (_) {
    _discardTemp(temp);
    rethrow;
  }
  writeChapterRanges(
    EpubParser.chaptersPathFor(textPath),
    EpubParser.textVersion,
    chapters,
  );

  final coverPath = package.coverPath;
  final cover = coverPath == null ? null : archive.bytes(coverPath);
  return EpubBookInfo(
    title: package.title,
    author: package.author,
    intro: package.intro,
    chapters: chapters,
    cover: cover == null || cover.isEmpty ? null : cover,
    coverExtension: coverPath == null ? null : p.url.extension(coverPath),
  );
}

/// 正文用到的插圖抽到這本書的插圖資料夾（[BookIllustrationStorage]，
/// 和轉好的文字檔在同一個書本資料夾）。已經有的圖和書裡的一模一樣才沿用，
/// 只寫到一半或壞掉的補成完整的。
void _extractImages(_Archive archive, Set<String> images, String textPath) {
  if (images.isEmpty) return;
  final dir = Directory(
    p.join(p.dirname(textPath), BookIllustrationStorage.folderName),
  )..createSync(recursive: true);
  for (final path in images) {
    final Uint8List? data;
    try {
      data = archive.verifiedBytes(path);
    } on FormatException catch (error) {
      // 書裡的這張圖自己就壞了：字照樣轉，原本有圖就留著。
      AppLog.w('EPUB 插圖讀不出來，略過：$error');
      continue;
    }
    if (data == null || data.isEmpty) continue;
    final target = File(BookIllustrationStorage.pathFor(dir.path, path));
    if (!_sameContent(target, data)) _replaceFile(target, data, textPath);
  }
}

bool _sameContent(File file, Uint8List data) {
  if (!file.existsSync() || file.lengthSync() != data.length) return false;
  final current = file.readAsBytesSync();
  if (current.length != data.length) return false;
  for (var i = 0; i < data.length; i++) {
    if (current[i] != data[i]) return false;
  }
  return true;
}

/// [data] 先完整寫在文字檔旁邊再換上 [target]：寫到一半被關掉時原本的圖還在。
/// 暫存檔和轉檔的其他中間檔同一種名字，留下的由 [BookAssetCleanup] 收走。
void _replaceFile(File target, Uint8List data, String textPath) {
  final temp = _createTemp(textPath);
  try {
    temp.writeAsBytesSync(data, flush: true);
    if (temp.lengthSync() != data.length) {
      throw FileSystemException('插圖沒有寫完整', temp.path);
    }
    temp.renameSync(target.path);
  } catch (_) {
    _discardTemp(temp);
    rethrow;
  }
}

/// [textPath] 旁邊一個還沒有人用的暫存檔：同時有好幾個工作在轉也各用各的。
File _createTemp(String textPath) {
  for (var stamp = DateTime.now().microsecondsSinceEpoch; ; stamp++) {
    final temp = File('$textPath.$stamp.${identityHashCode(textPath)}.tmp');
    try {
      return temp..createSync(recursive: true, exclusive: true);
    } on PathExistsException {
      // 別的工作剛好用了這個名字，換下一個。
    }
  }
}

void _discardTemp(File temp) {
  try {
    if (temp.existsSync()) temp.deleteSync();
  } on FileSystemException {
    // 清除失敗不蓋掉原本的錯誤。
  }
}

/// 一章在 EPUB 閱讀順序（spine）裡的範圍：從第 [startSpine] 個檔案的
/// [startFragment]（null 是檔案開頭）讀到第 [endSpine] 個檔案的
/// [endFragment] 之前（null 是讀完整個檔案）。
class _Range {
  const _Range({
    this.title,
    this.isPreface = false,
    required this.startSpine,
    required this.endSpine,
    this.startFragment,
    this.endFragment,
    this.isVolume = false,
  });

  /// 沒有目錄或在第一條目錄之前時，邊讀正文邊找第一個標題。
  final String? title;
  final bool isPreface;
  final bool isVolume;
  final int startSpine;
  final String? startFragment;
  final int endSpine;
  final String? endFragment;
}

/// 照書內目錄切章；目錄第一個條目之前的檔案（版權頁、序）併成一章。
/// 沒有能用的目錄時一個檔案一章。
Iterable<_Range> _chapterRanges(_Package package) sync* {
  _TocEntry? previous;
  var start = 0;
  for (final entry in package.toc) {
    final spine = package.spineIndexOf(entry.path);
    // 往回指的條目（附錄指回正文）會讓前後章重疊，不列。
    if (spine == null || spine < start) continue;
    if (previous != null || spine > 0 || entry.fragment != null) {
      yield _Range(
        title: previous?.title,
        isPreface: previous == null,
        isVolume: previous?.isVolume ?? false,
        startSpine: start,
        startFragment: previous?.fragment,
        endSpine: entry.fragment == null ? spine - 1 : spine,
        endFragment: entry.fragment,
      );
    }
    previous = entry;
    start = spine;
  }
  if (previous == null) {
    for (var i = 0; i < package.spine.length; i++) {
      yield _Range(startSpine: i, endSpine: i);
    }
  } else {
    yield _Range(
      title: previous.title,
      isVolume: previous.isVolume,
      startSpine: start,
      startFragment: previous.fragment,
      endSpine: package.spine.length - 1,
    );
  }
}

class _TocEntry {
  const _TocEntry(this.title, this.path, this.fragment, this.isVolume);

  final String title;
  final String path;
  final String? fragment;

  /// 目錄裡底下還有條目（同 Legado 標成分卷）。
  final bool isVolume;
}

class _Archive {
  _Archive(this._archive);

  final BoundedZipArchive _archive;

  Uint8List? bytes(String path) => _archive.read(path);

  /// 同 [bytes]，另外核對長度與檢查碼，和壓縮檔目錄記的不同時丟
  /// [FormatException]。
  Uint8List? verifiedBytes(String path) =>
      _archive.entry(path)?.read(verify: true);

  bool contains(String path) => _archive.contains(path);

  XmlDocument xml(String path) {
    final data = bytes(path);
    if (data == null) throw EpubFormatException(_brokenMessage);
    return XmlDocument.parse(_decode(data));
  }
}

/// container.xml 指到的 OPF：書名、作者、閱讀順序、目錄與封面。
class _Package {
  _Package({
    required this.title,
    required this.author,
    required this.intro,
    required this.spine,
    required this.toc,
    required this.coverPath,
  }) : _spineIndex = {for (var i = spine.length - 1; i >= 0; i--) spine[i]: i},
       _spineIndexIgnoringCase = {
         for (var i = spine.length - 1; i >= 0; i--) spine[i].toLowerCase(): i,
       };

  final String? title;
  final String? author;
  final String? intro;
  final List<String> spine;
  final List<_TocEntry> toc;
  final String? coverPath;
  final Map<String, int> _spineIndex;
  final Map<String, int> _spineIndexIgnoringCase;

  /// 先比完整路徑；目錄的大小寫寫錯時才不分大小寫找。
  int? spineIndexOf(String path) =>
      _spineIndex[path] ?? _spineIndexIgnoringCase[path.toLowerCase()];

  static _Package read(_Archive archive) {
    final container = archive.xml('META-INF/container.xml');
    final rootfiles = _elements(container, 'rootfile').toList();
    final rootfile =
        rootfiles
            .where(
              (e) =>
                  e.getAttribute('media-type') ==
                  'application/oebps-package+xml',
            )
            .firstOrNull ??
        rootfiles.firstOrNull;
    final opfPath = rootfile?.getAttribute('full-path');
    if (opfPath == null || opfPath.isEmpty) {
      throw EpubFormatException(_brokenMessage);
    }
    final opf = archive.xml(opfPath);
    final opfDir = p.url.dirname(opfPath);

    final items = <String, _ManifestItem>{};
    for (final item in _elements(opf, 'item')) {
      final id = item.getAttribute('id');
      final href = item.getAttribute('href');
      if (id == null || href == null) continue;
      items[id] = _ManifestItem(
        path: _resolve(opfDir, href),
        mediaType: item.getAttribute('media-type') ?? '',
        properties: (item.getAttribute('properties') ?? '').split(' '),
      );
    }

    final spine = [
      for (final ref in _elements(opf, 'itemref'))
        if (items[ref.getAttribute('idref')] case final item?
            when item.isDocument)
          item.path,
    ];
    if (spine.isEmpty) throw EpubFormatException('EPUB 裡沒有文字');

    final nav = items.values
        .where((item) => item.properties.contains('nav'))
        .firstOrNull;
    final spineToc = _elements(opf, 'spine').firstOrNull?.getAttribute('toc');
    final ncx =
        items[spineToc] ??
        items.values
            .where((item) => item.mediaType == 'application/x-dtbncx+xml')
            .firstOrNull;
    var toc = nav == null ? const <_TocEntry>[] : _navToc(archive, nav.path);
    if (toc.isEmpty && ncx != null) toc = _ncxToc(archive, ncx.path);

    return _Package(
      title: _text(_elements(opf, 'title').firstOrNull),
      author: _text(_elements(opf, 'creator').firstOrNull),
      intro: _intro(_elements(opf, 'description').firstOrNull),
      spine: spine,
      toc: toc,
      coverPath: _coverPath(opf, items),
    );
  }

  /// 照 Legado：第一個 `description`，看起來是 HTML（`<` 開頭、`>` 結尾）時
  /// 只取文字，否則照原樣。
  static String? _intro(XmlElement? element) {
    final text = element?.innerText.trim() ?? '';
    if (text.isEmpty) return null;
    if (!text.startsWith('<') || !text.endsWith('>')) return text;
    final plain = _collapse(html_parser.parse(text).body?.text ?? '');
    return plain.isEmpty ? null : plain;
  }

  static String? _coverPath(XmlDocument opf, Map<String, _ManifestItem> items) {
    final declared = items.values
        .where((item) => item.properties.contains('cover-image'))
        .firstOrNull;
    if (declared != null) return declared.path;

    for (final meta in _elements(opf, 'meta')) {
      if (meta.getAttribute('name') != 'cover') continue;
      final item = items[meta.getAttribute('content')];
      if (item != null && item.isImage) return item.path;
    }

    for (final MapEntry(key: id, value: item) in items.entries) {
      if (item.isImage &&
          (id.toLowerCase().contains('cover') ||
              p.url.basename(item.path).toLowerCase().contains('cover'))) {
        return item.path;
      }
    }
    return null;
  }

  /// EPUB 3 的目錄頁：`<nav epub:type="toc">` 裡的連結依序就是章節。
  static List<_TocEntry> _navToc(_Archive archive, String path) {
    final data = archive.bytes(path);
    if (data == null) return const [];
    final navs = _parseHtml(data).getElementsByTagName('nav');
    final toc =
        navs
            .where(
              (nav) => (nav.attributes['epub:type'] ?? '')
                  .split(' ')
                  .contains('toc'),
            )
            .firstOrNull ??
        navs.firstOrNull;
    if (toc == null) return const [];
    final dir = p.url.dirname(path);
    final entries = <_TocEntry>[];
    _navItems(toc, dir, entries);
    if (entries.isNotEmpty) return entries;
    // 沒有照 `<li>` 寫的目錄：連結依序攤平。
    return [
      for (final link in toc.getElementsByTagName('a'))
        ?_tocEntry(dir, _collapse(link.text), link.attributes['href']),
    ];
  }

  /// [parent] 底下的每個 `<li>` 依文件順序是一條：卷名是它自己的連結（沒有
  /// 連結的標題指向底下第一個連結），底下還有 `<li>` 的是分卷。
  static void _navItems(
    dom.Element parent,
    String dir,
    List<_TocEntry> entries,
  ) {
    for (final child in parent.children) {
      if (child.localName != 'li') {
        _navItems(child, dir, entries);
        continue;
      }
      final label = child.children
          .where((e) => e.localName != 'ol' && e.localName != 'ul')
          .firstOrNull;
      // 沒有包在元素裡的卷名（`<li>第一卷<ol>…`）取 `<li>` 自己的字。
      final title =
          label?.text ??
          child.nodes.whereType<dom.Text>().map((t) => t.data).join();
      final nested = child.getElementsByTagName('li').isNotEmpty;
      final link = label?.localName == 'a'
          ? label
          : label?.getElementsByTagName('a').firstOrNull;
      final href =
          link?.attributes['href'] ??
          (nested
              ? child.getElementsByTagName('a').firstOrNull?.attributes['href']
              : null);
      final entry = _tocEntry(dir, _collapse(title), href, isVolume: nested);
      if (entry != null) entries.add(entry);
      _navItems(child, dir, entries);
    }
  }

  /// EPUB 2 的 NCX：巢狀的 navPoint 依文件順序攤平。
  static List<_TocEntry> _ncxToc(_Archive archive, String path) {
    final XmlDocument ncx;
    try {
      ncx = archive.xml(path);
    } on FormatException {
      return const [];
    } on EpubFormatException {
      return const [];
    }
    final dir = p.url.dirname(path);
    return [
      for (final point in _elements(ncx, 'navPoint'))
        ?_tocEntry(
          dir,
          _text(_child(point, 'navLabel')),
          // 沒有自己位置的卷名指向底下第一章。
          _child(point, 'content')?.getAttribute('src') ??
              point.descendantElements
                  .where((e) => e.localName == 'content')
                  .firstOrNull
                  ?.getAttribute('src'),
          isVolume: _child(point, 'navPoint') != null,
        ),
    ];
  }

  static _TocEntry? _tocEntry(
    String dir,
    String? title,
    String? href, {
    bool isVolume = false,
  }) {
    if (title == null || title.isEmpty || href == null || href.isEmpty) {
      return null;
    }
    final hash = href.indexOf('#');
    final fragment = hash < 0 ? '' : href.substring(hash + 1);
    return _TocEntry(
      title,
      _resolve(dir, href),
      fragment.isEmpty ? null : _decodeComponent(fragment),
      isVolume,
    );
  }
}

class _ManifestItem {
  const _ManifestItem({
    required this.path,
    required this.mediaType,
    required this.properties,
  });

  final String path;
  final String mediaType;
  final List<String> properties;

  /// 書架封面畫得出來的點陣圖；SVG 不算。
  bool get isImage =>
      mediaType.startsWith('image/') && mediaType != 'image/svg+xml';

  bool get isDocument =>
      mediaType == 'application/xhtml+xml' ||
      mediaType == 'text/html' ||
      const {
        '.xhtml',
        '.html',
        '.htm',
      }.contains(p.url.extension(path).toLowerCase());
}

/// 把 spine 裡的 XHTML 轉成一段一行的純文字。
class _EpubText {
  _EpubText(this._archive, this._package);

  final _Archive _archive;
  final _Package _package;
  ({int spine, dom.Document document, _Anchors? anchors})? _shared;

  /// 正文用到的插圖（EPUB 裡的路徑），轉完抽出來（[_extractImages]）。
  final Set<String> images = {};

  /// [href]（相對於第 [spine] 個檔案）這張圖的標記；封面（已是書架封面）、
  /// 找不到的檔案與 SVG（畫不出來）不留標記。
  String _imageMarker(int spine, String href) {
    final path = _resolve(p.url.dirname(_package.spine[spine]), href);
    if (path.isEmpty ||
        path == _package.coverPath ||
        p.url.extension(path).toLowerCase() == '.svg' ||
        !_archive.contains(path)) {
      return '';
    }
    images.add(path);
    return '<img src="$path">';
  }

  static const _blockTags = {
    'address',
    'article',
    'aside',
    'blockquote',
    'body',
    'br',
    'caption',
    'dd',
    'div',
    'dl',
    'dt',
    'figcaption',
    'figure',
    'footer',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'header',
    'hr',
    'li',
    'main',
    'nav',
    'ol',
    'p',
    'pre',
    'section',
    'table',
    'tr',
    'ul',
  };

  /// 不是正文的元素：注音（ruby 的 rt、rp）只留本字，圖片與多媒體略過。
  static const _skippedTags = {
    'audio',
    'head',
    'iframe',
    'img',
    'math',
    'noscript',
    'object',
    'rp',
    'rt',
    'script',
    'style',
    'svg',
    'template',
    'video',
  };

  String readRange(_Range range, void Function(String) add) {
    var title = range.title;
    // 結束在開始之前是空範圍（卷名和第一章指向同一個檔案），不讀。
    final last = math.min(range.endSpine, _package.spine.length - 1);
    for (var spine = range.startSpine; spine <= last; spine++) {
      final opened = _open(spine);
      if (opened == null) continue;
      final document = opened.document;
      title ??= _documentTitle(document);
      final body = document.body;
      if (body == null) continue;
      final startId = spine == range.startSpine ? range.startFragment : null;
      final stopId = spine == range.endSpine ? range.endFragment : null;
      final anchors = startId == null && stopId == null
          ? null
          : opened.anchors ?? _Anchors(body);
      if (stopId != null) {
        _shared = (spine: spine, document: document, anchors: anchors);
      }
      // 錨點在檔案裡找不到時當作沒有錨點：從頭讀、讀到尾。
      _TextWalker(
          add,
          startId: startId != null && anchors!.has(startId) ? startId : null,
          stopId: stopId != null && anchors!.has(stopId) ? stopId : null,
          anchors: anchors,
          imageMarker: (href) => _imageMarker(spine, href),
        )
        ..walk(body)
        ..endBlock();
    }
    if (range.isPreface && (title == null || title == _package.title)) {
      return '前言';
    }
    return title ?? '第 ${range.startSpine + 1} 章';
  }

  /// 檔案的第一個標題或 `<title>`，給沒有目錄條目的章節當章名。
  String? _documentTitle(dom.Document document) {
    for (final selector in const ['h1', 'h2', 'h3', 'title']) {
      final element = document.querySelector(selector);
      final title = element == null ? '' : _collapse(element.text);
      if (title.isNotEmpty) return title;
    }
    return null;
  }

  /// 目錄只往後走；只有錨點切在同一檔時才會再用到它。
  ({dom.Document document, _Anchors? anchors})? _open(int spine) {
    final shared = _shared;
    _shared = null;
    if (shared != null && shared.spine == spine) {
      return (document: shared.document, anchors: shared.anchors);
    }
    final data = _archive.bytes(_package.spine[spine]);
    return data == null ? null : (document: _parseHtml(data), anchors: null);
  }
}

class _TextWalker {
  _TextWalker(
    this._add, {
    required this.startId,
    required this.stopId,
    required this.imageMarker,
    _Anchors? anchors,
  }) : _started = startId == null,
       _path = startId == null
           ? const {}
           : anchors!.pathTo(startId, before: stopId);

  final void Function(String) _add;
  final _buffer = StringBuffer();
  final String? startId;
  final String? stopId;

  /// 一張圖（`src` 或 SVG 裡 `<image>` 的連結）在正文裡寫成什麼。
  final String Function(String href) imageMarker;
  bool _started;

  /// 從 body 到起點，每一層要走第幾個子節點。還沒到起點時只走這一條，前面的
  /// 章不重走。
  final Map<dom.Node, int> _path;
  bool _stopped = false;
  int _preDepth = 0;

  /// 一段一行，略過空行。`pre` 裡原有的換行也保留。
  void endBlock() {
    if (_buffer.isEmpty) return;
    final text = _buffer.toString();
    _buffer.clear();
    // 一起交出同一段裡的換行，避免切開路徑含換行的插圖標記。
    final content = text.contains('\n')
        ? text
              .split('\n')
              .map((line) => line.trim())
              .where((line) => line.isNotEmpty)
              .join('\n')
        : text.trim();
    if (content.isNotEmpty) _add(content);
  }

  void walk(dom.Node node) {
    if (_stopped) return;
    if (node is dom.Text) {
      if (!_started) return;
      _buffer.write(
        _preDepth > 0 ? node.data : node.data.replaceAll(_whitespace, ' '),
      );
      return;
    }
    if (node is! dom.Element) {
      for (final child in node.nodes) {
        walk(child);
      }
      return;
    }

    final id = node.attributes['id'];
    if (stopId != null && id == stopId) {
      _stopped = true;
      return;
    }
    if (!_started && id == startId) _started = true;

    final tag = node.localName?.toLowerCase() ?? '';
    // 插圖在字的位置留標記（ADR 0050）；包在 SVG 裡的（常見於封面與
    // 插圖頁）取裡面的 <image>。
    if (tag == 'img') {
      final src = node.attributes['src'];
      if (_started && src != null) _buffer.write(imageMarker(src));
      return;
    }
    if (tag == 'svg') {
      if (!_started) return;
      for (final image in node.querySelectorAll('image')) {
        // SVG 裡的 xlink:href 是帶命名空間的屬性，鍵不是字串，照名字找。
        final href = image.attributes.entries
            .where((e) => '${e.key}' == 'xlink:href' || '${e.key}' == 'href')
            .firstOrNull
            ?.value;
        if (href != null) {
          endBlock();
          _buffer.write(imageMarker(href));
          endBlock();
        }
      }
      return;
    }
    if (_EpubText._skippedTags.contains(tag)) return;
    final block = _EpubText._blockTags.contains(tag);
    if (block && _started) endBlock();
    if (tag == 'pre') _preDepth++;
    final nodes = node.nodes;
    final first = _started ? 0 : _path[node] ?? nodes.length;
    for (var i = first; i < nodes.length && !_stopped; i++) {
      walk(nodes[i]);
    }
    if (tag == 'pre') _preDepth--;
    if (!_started) return;
    if (block) {
      endBlock();
    } else if (tag == 'td' || tag == 'th') {
      _buffer.write(' ');
    }
  }
}

final _whitespace = RegExp(r'[ \t\r\n\f]+');

/// 一個檔案裡的錨點，同一檔切成很多章時只找一次。同名的取 [_TextWalker] 走得
/// 到的第一個。
///
/// 不用 `getElementById`：它走 CSS 選擇器，數字開頭或帶點的 id 會出錯。
class _Anchors {
  _Anchors(dom.Element body) {
    _collect(body, reachable: true);
  }

  /// [order] 是文件順序；圖片、注音這類不讀的元素裡面的走不到，是 null。
  final _found = <String, ({int? order, dom.Element element})>{};
  int _order = 0;

  /// 每個元素是父節點的第幾個子節點。
  final _positions = Map<dom.Node, int>.identity();

  void _collect(dom.Element element, {required bool reachable}) {
    final id = element.attributes['id'];
    if (id != null && _found[id]?.order == null) {
      final order = reachable ? _order++ : null;
      if (order != null || !_found.containsKey(id)) {
        _found[id] = (order: order, element: element);
      }
    }
    final inside =
        reachable &&
        !_EpubText._skippedTags.contains(element.localName?.toLowerCase());
    for (final (i, child) in element.nodes.indexed) {
      if (child is! dom.Element) continue;
      _positions[child] = i;
      _collect(child, reachable: inside);
    }
  }

  bool has(String id) => _found.containsKey(id);

  /// 從 body 走到 [id] 的路：每一層的節點要走第幾個子節點。走不到，或終點
  /// [before] 排在起點之前時是空的，這一章沒有字。
  Map<dom.Node, int> pathTo(String id, {String? before}) {
    final start = _found[id]!;
    final order = start.order;
    if (order == null) return const {};
    final stop = before == null ? null : _found[before]!.order;
    if (stop != null && stop <= order) return const {};
    final path = Map<dom.Node, int>.identity();
    dom.Node node = start.element;
    var position = _positions[node];
    while (position != null) {
      node = node.parentNode!;
      path[node] = position;
      position = _positions[node];
    }
    return path;
  }
}

Iterable<XmlElement> _elements(XmlDocument document, String localName) =>
    document.descendantElements.where((e) => e.localName == localName);

XmlElement? _child(XmlElement parent, String localName) =>
    parent.childElements.where((e) => e.localName == localName).firstOrNull;

String? _text(XmlElement? element) {
  if (element == null) return null;
  final text = _collapse(element.innerText);
  return text.isEmpty ? null : text;
}

String _collapse(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();

/// zip 裡的路徑：去掉錨點與查詢字串、解開百分比編碼，再相對 [dir] 正規化。
String _resolve(String dir, String href) {
  var path = href;
  final cut = path.indexOf(RegExp('[#?]'));
  if (cut >= 0) path = path.substring(0, cut);
  path = _decodeComponent(path);
  final joined = path.startsWith('/')
      ? path.substring(1)
      : p.url.join(dir == '.' ? '' : dir, path);
  return p.url.normalize(joined);
}

String _decodeComponent(String value) {
  try {
    return Uri.decodeComponent(value);
  } on ArgumentError {
    return value;
  }
}

final _xmlEncoding = RegExp(
  r'''^\s*<\?xml[^>]*encoding\s*=\s*["']([^"']+)["']''',
  caseSensitive: false,
);

String _decode(Uint8List data) {
  // UTF-16 看 BOM，沒有 BOM 時看 `<?` 兩個字的位元組順序（XML 規格附錄 F）。
  if (data.length >= 2) {
    final (a, b) = (data[0], data[1]);
    final littleEndian = (a == 0xFF && b == 0xFE) || (a == 0x3C && b == 0x00);
    final bigEndian = (a == 0xFE && b == 0xFF) || (a == 0x00 && b == 0x3C);
    if (littleEndian || bigEndian) {
      final hasBom = a == 0xFF || a == 0xFE;
      return EncodingDetect.decodeWithCharset(
        hasBom ? Uint8List.sublistView(data, 2) : data,
        littleEndian ? 'UTF-16LE' : 'UTF-16BE',
      );
    }
  }
  final head = latin1.decode(
    data.length > 200 ? Uint8List.sublistView(data, 0, 200) : data,
  );
  final declared = _xmlEncoding.firstMatch(head)?.group(1)?.toLowerCase();
  if (declared != null && declared != 'utf-8' && declared != 'utf8') {
    return EncodingDetect.decodeWithCharset(data, declared);
  }
  final hasBom =
      data.length >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF;
  return utf8.decode(
    hasBom ? Uint8List.sublistView(data, 3) : data,
    allowMalformed: true,
  );
}

/// XHTML 交給寬鬆的 HTML 解析器。HTML 不認得非空元素的自閉寫法，
/// `<title/>` 會把後面整份當成標題吞掉，先展開成成對標籤。
dom.Document _parseHtml(Uint8List data) {
  final source = _decode(data).replaceAllMapped(_selfClosing, (match) {
    final tag = match.group(1)!;
    if (_voidTags.contains(tag.toLowerCase())) return match.group(0)!;
    return '<$tag${match.group(2) ?? ''}></$tag>';
  });
  return html_parser.parse(source);
}

/// 屬性值放在引號裡，裡面可以有 `>`（`data-note="1 > 0"`）。
final _selfClosing = RegExp(
  r'''<([A-Za-z][\w:.-]*)((?:\s+[^\s=/>"']+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'>]+))?)*)\s*/>''',
);

const _voidTags = {
  'area',
  'base',
  'br',
  'col',
  'embed',
  'hr',
  'img',
  'input',
  'link',
  'meta',
  'param',
  'source',
  'track',
  'wbr',
};
