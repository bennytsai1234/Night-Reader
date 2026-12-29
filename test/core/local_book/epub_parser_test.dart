import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/backup/export_book_service.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/local_book/epub_chapter_writer.dart';
import 'package:night_reader/core/local_book/epub_parser.dart';
import 'package:night_reader/core/local_book/txt_parser.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/book_asset_cleanup.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/storage/book_storage_key.dart';
import 'package:night_reader/core/storage/bounded_zip_archive.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../support/archive_fixtures.dart';

const _container = '''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';

String _xhtml(String body, {String title = ''}) =>
    '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head>${title.isEmpty ? '<title/>' : '<title>$title</title>'}<link rel="stylesheet" href="s.css"/></head>
<body>$body</body>
</html>''';

final _png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);

/// EPUB 3：封面頁只有圖、版權頁在目錄之前、兩章共用一個檔案靠錨點分開、
/// 一章跨兩個檔案。
Map<String, Object> _epub3() => {
  'mimetype': 'application/epub+zip',
  'META-INF/container.xml': _container,
  'OEBPS/content.opf': '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>測試之書</dc:title>
    <dc:creator>某作者</dc:creator>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="img" href="images/c%201.png" media-type="image/png" properties="cover-image"/>
    <item id="cover" href="Text/cover.xhtml" media-type="application/xhtml+xml"/>
    <item id="copy" href="Text/copyright.xhtml" media-type="application/xhtml+xml"/>
    <item id="a" href="Text/a.xhtml" media-type="application/xhtml+xml"/>
    <item id="b1" href="Text/b1.xhtml" media-type="application/xhtml+xml"/>
    <item id="b2" href="Text/b2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="cover"/>
    <itemref idref="copy"/>
    <itemref idref="a"/>
    <itemref idref="b1"/>
    <itemref idref="b2"/>
  </spine>
</package>''',
  'OEBPS/nav.xhtml': _xhtml('''
<nav epub:type="landmarks"><ol><li><a href="Text/cover.xhtml">封面</a></li></ol></nav>
<nav epub:type="toc"><ol>
  <li><a href="Text/a.xhtml">第一章 起點</a></li>
  <li><a href="Text/a.xhtml#ch2">第二章 岔路</a>
    <ol><li><a href="Text/b1.xhtml">第三章 遠方</a></li></ol>
  </li>
</ol></nav>'''),
  'OEBPS/images/c 1.png': _png,
  'OEBPS/Text/cover.xhtml': _xhtml(
    '<div><img src="../images/c%201.png"/></div>',
  ),
  'OEBPS/Text/copyright.xhtml': _xhtml('<p>版權所有</p>', title: '版權頁'),
  'OEBPS/Text/a.xhtml': _xhtml('''
<h1>第一章 起點</h1>
<p>他走進
  <ruby>森<rt>sēn</rt></ruby>林。</p>
<p>第二行<br/>換行</p>
<h2 id="ch2">第二章 岔路</h2>
<p>岔路口。</p>'''),
  'OEBPS/Text/b1.xhtml': _xhtml('<h1>第三章 遠方</h1><p>上半</p>'),
  'OEBPS/Text/b2.xhtml': _xhtml('<p>下半</p><script>bad()</script>'),
};

/// EPUB 2：NCX 巢狀目錄，卷名頁只有卷名。
Map<String, Object> _epub2() => {
  'mimetype': 'application/epub+zip',
  'META-INF/container.xml': _container,
  'OEBPS/content.opf': '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" xmlns:opf="http://www.idpf.org/2007/opf" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>二版書</dc:title>
    <meta name="cover" content="cov"/>
  </metadata>
  <manifest>
    <opf:item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <opf:item id="cov" href="cover.jpg" media-type="image/jpeg"/>
    <opf:item id="v1" href="v1.html" media-type="application/xhtml+xml"/>
    <opf:item id="c1" href="c1.html" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="v1"/>
    <itemref idref="c1"/>
  </spine>
</package>''',
  'OEBPS/toc.ncx': '''<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <navMap>
    <navPoint id="p1"><navLabel><text>第一卷</text></navLabel><content src="v1.html"/>
      <navPoint id="p2"><navLabel><text>第一章</text></navLabel><content src="c1.html"/></navPoint>
    </navPoint>
  </navMap>
</ncx>''',
  'OEBPS/cover.jpg': _png,
  'OEBPS/v1.html': _xhtml('<h1>第一卷</h1>'),
  'OEBPS/c1.html': _xhtml('<h1>第一章</h1><p>正文。</p>'),
};

/// 第一卷底下兩章，卷名和第一章指向同一個檔案。[nav] 時用 EPUB 3 的目錄頁，
/// 卷名是沒有連結的 `<span>`；否則用 NCX。[description] 是 OPF 的簡介。
Map<String, Object> _volumes({bool nav = false, String? description}) => {
  'mimetype': 'application/epub+zip',
  'META-INF/container.xml': _container,
  'OEBPS/content.opf':
      '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>分卷之書</dc:title>
    ${description == null ? '' : '<dc:description>$description</dc:description>'}
  </metadata>
  <manifest>
    ${nav ? '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>' : '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'}
    <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine${nav ? '' : ' toc="ncx"'}><itemref idref="c1"/><itemref idref="c2"/></spine>
</package>''',
  if (nav)
    'OEBPS/nav.xhtml': _xhtml(
      '''
<nav epub:type="toc"><ol>
  <li><span>第一卷</span>
    <ol><li><a href="c1.xhtml">第一章</a></li><li><a href="c2.xhtml">第二章</a></li></ol>
  </li>
</ol></nav>''',
    )
  else
    'OEBPS/toc.ncx': '''<?xml version="1.0"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap>
  <navPoint><navLabel><text>第一卷</text></navLabel><content src="c1.xhtml"/>
    <navPoint><navLabel><text>第一章</text></navLabel><content src="c1.xhtml"/></navPoint>
    <navPoint><navLabel><text>第二章</text></navLabel><content src="c2.xhtml"/></navPoint>
  </navPoint>
</navMap></ncx>''',
  'OEBPS/c1.xhtml': _xhtml('<h1>第一章</h1><p>甲</p>'),
  'OEBPS/c2.xhtml': _xhtml('<h1>第二章</h1><p>乙</p>'),
};

/// 沒有目錄：一個檔案一章，章名取第一個標題。
Map<String, Object> _noToc() => {
  'mimetype': 'application/epub+zip',
  'META-INF/container.xml': _container,
  'OEBPS/content.opf': '''<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
  <metadata/>
  <manifest>
    <item id="x" href="x.xhtml" media-type="application/xhtml+xml"/>
    <item id="y" href="y.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="x"/><itemref idref="y"/></spine>
</package>''',
  'OEBPS/x.xhtml': _xhtml('<h2>序章</h2><p>甲</p>'),
  'OEBPS/y.xhtml': _xhtml('<p>乙</p>'),
};

/// 由 TXT 轉成的 EPUB：目錄只有「封面」一條，整本書在同一章。
Map<String, Object> _coarseToc() {
  final body = StringBuffer('<p>本書由某站整理</p>');
  for (final title in ['第一回 甲', '第二回 乙']) {
    body.write('<p>$title</p>');
    for (var i = 0; i < 300; i++) {
      body.write('<p>${'字' * 99}</p>');
    }
  }
  return {
    'mimetype': 'application/epub+zip',
    'META-INF/container.xml': _container,
    'OEBPS/content.opf': '''<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
  <metadata/>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="x" href="x.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx"><itemref idref="x"/></spine>
</package>''',
    'OEBPS/toc.ncx': '''<?xml version="1.0"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap>
  <navPoint id="p"><navLabel><text>封面</text></navLabel><content src="x.xhtml"/></navPoint>
</navMap></ncx>''',
    'OEBPS/x.xhtml': _xhtml(body.toString()),
  };
}

/// 閱讀順序就是 [docs] 的順序，目錄（NCX）是 [toc] 的（章名, href）。
Map<String, Object> _simple(
  Map<String, Object> docs,
  List<(String, String)> toc,
) {
  final ids = [for (var i = 0; i < docs.length; i++) 'd$i'];
  final hrefs = docs.keys.toList();
  return {
    'mimetype': 'application/epub+zip',
    'META-INF/container.xml': _container,
    'OEBPS/content.opf':
        '''<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
  <metadata/>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    ${[for (var i = 0; i < ids.length; i++) '<item id="${ids[i]}" href="${hrefs[i]}" media-type="application/xhtml+xml"/>'].join('\n')}
  </manifest>
  <spine toc="ncx">${ids.map((id) => '<itemref idref="$id"/>').join()}</spine>
</package>''',
    'OEBPS/toc.ncx':
        '''<?xml version="1.0"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap>
${[for (final (title, href) in toc) '<navPoint><navLabel><text>$title</text></navLabel><content src="$href"/></navPoint>'].join('\n')}
</navMap></ncx>''',
    for (final MapEntry(:key, :value) in docs.entries) 'OEBPS/$key': value,
  };
}

/// 接近實測最大值的大書：長章節加多張高雜訊的圖（圖才壓不小）。
Map<String, Object> _largeEpub() {
  const count = 100;
  const imageBytes = 2 << 20;
  final manifest = StringBuffer();
  final spine = StringBuffer();
  final entries = <String, Object>{
    'mimetype': 'application/epub+zip',
    'META-INF/container.xml': _container,
  };
  for (var i = 0; i < count; i += 1) {
    manifest.write(
      '<item id="c$i" href="Text/$i.xhtml" media-type="application/xhtml+xml"/>',
    );
    spine.write('<itemref idref="c$i"/>');
    entries['OEBPS/Text/$i.xhtml'] = _xhtml(
      '<p>${'字' * 30000}</p>'
      '<p><img src="../images/$i.png"/></p>',
    );
  }
  for (var i = 0; i < count; i += 1) {
    manifest.write(
      '<item id="i$i" href="images/$i.png" media-type="image/png"/>',
    );
    final data = Uint8List(_png.length + imageBytes)
      ..setRange(0, _png.length, _png);
    for (var j = 0; j < imageBytes; j += 1) {
      data[_png.length + j] = (j * 31 + i * 7 + (j >> 3)) & 0xff;
    }
    entries['OEBPS/images/$i.png'] = data;
  }
  entries['OEBPS/content.opf'] =
      '''<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
  <metadata/>
  <manifest>$manifest</manifest>
  <spine>$spine</spine>
</package>''';
  return entries;
}

List<int> _utf16le(String text) => [
  0xFF,
  0xFE,
  for (final unit in text.codeUnits) ...[unit & 0xFF, unit >> 8],
];

class _DirPathProvider extends PathProviderPlatform {
  _DirPathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}

/// [entries]（路徑 → 文字或位元組）包成一個 ZIP。
Uint8List _zip(Map<String, Object> entries) {
  final archive = Archive();
  entries.forEach((path, content) {
    archive.addFile(
      ArchiveFile.bytes(
        path,
        content is String ? utf8.encode(content) : content as List<int>,
      ),
    );
  });
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('epub_parser_test');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _DirPathProvider(dir.path);
    addTearDown(() => PathProviderPlatform.instance = previous);
  });

  tearDown(() async {
    await LocalBookService().closeOpenFile();
    await dir.delete(recursive: true);
  });

  Future<String> write(
    String name,
    Map<String, Object> entries, {
    Uint8List Function(Uint8List bytes)? patch,
  }) async {
    final file = File(p.join(dir.path, name));
    final encoded = _zip(entries);
    await file.writeAsBytes(patch == null ? encoded : patch(encoded));
    return file.path;
  }

  /// 轉好的純文字檔裡每一章的字。
  Future<(EpubBookInfo, List<String>)> convertWithLimits(
    String epubPath,
    ArchiveLimit limits, {
    String folder = 'out',
  }) async {
    final textPath = p.join(dir.path, folder, 'text.txt');
    final info = await EpubParser.convert(epubPath, textPath, limits: limits);
    final bytes = await File(textPath).readAsBytes();
    return (
      info,
      [
        for (final chapter in info.chapters)
          utf8.decode(bytes.sublist(chapter.start, chapter.end)),
      ],
    );
  }

  Future<(EpubBookInfo, List<String>)> convert(String epubPath) =>
      convertWithLimits(epubPath, ArchiveLimits.epub);

  test('EPUB 3 照目錄分章，錨點切開同一檔、跨檔併成一章、純圖頁不列', () async {
    final (info, texts) = await convert(await write('book3.epub', _epub3()));

    expect(info.title, '測試之書');
    expect(info.author, '某作者');
    expect(info.cover, _png);
    expect(info.coverExtension, '.png');
    expect(info.chapters.map((c) => c.title), [
      '版權頁',
      '第一章 起點',
      '第二章 岔路',
      '第三章 遠方',
    ]);
    expect(texts, [
      '版權所有',
      '第一章 起點\n他走進 森林。\n第二行\n換行',
      '第二章 岔路\n岔路口。',
      '第三章 遠方\n上半\n下半',
    ]);
    // 底下還有條目的是分卷，卷首的字照樣讀得到。
    expect(info.chapters.map((c) => c.isVolume), [false, false, true, false]);
  });

  test('目錄的上層標成分卷；只有卷名、和第一章指向同一處的也留成一列', () async {
    for (final nav in [false, true]) {
      final (info, texts) = await convert(
        await write('volumes-$nav.epub', _volumes(nav: nav)),
      );

      expect(info.chapters.map((c) => c.title), ['第一卷', '第一章', '第二章']);
      expect(info.chapters.map((c) => c.isVolume), [true, false, false]);
      expect(texts, ['第一卷', '第一章\n甲', '第二章\n乙']);
    }
  });

  test('讀 OPF 的簡介，是 HTML 時只取文字', () async {
    final (plain, _) = await convert(
      await write('intro.epub', _volumes(description: '一段簡介。')),
    );
    expect(plain.intro, '一段簡介。');

    final (html, _) = await convert(
      await write(
        'intro-html.epub',
        _volumes(description: '&lt;p&gt;第一段&lt;/p&gt;&lt;p&gt;第二段&lt;/p&gt;'),
      ),
    );
    expect(html.intro, '第一段第二段');

    final (none, _) = await convert(await write('no-intro.epub', _volumes()));
    expect(none.intro, isNull);

    final imported = await LocalBookService().importBook(
      await write('intro-import.epub', _volumes(description: '一段簡介。')),
    );
    expect(imported!.book.intro, '一段簡介。');
  });

  test('插圖在原位置留標記、圖抽到插圖資料夾；只有圖的章併到下一章開頭', () async {
    final path = await write(
      'pictures.epub',
      _simple(
        {
          'Text/color.xhtml': _xhtml(
            '<svg><image xlink:href="../Images/color.png"/></svg>',
          ),
          'Text/one.xhtml': _xhtml(
            '<h1>第一章</h1><p>前文</p><p><img src="../Images/in%20line.png"/></p>'
            '<p>後文<img src="../Images/gone.png"/></p>',
          ),
          'Text/end.xhtml': _xhtml('<img src="../Images/color.png"/>'),
        },
        [
          ('彩頁', 'Text/color.xhtml'),
          ('第一章', 'Text/one.xhtml'),
          ('後記插圖', 'Text/end.xhtml'),
        ],
      )..addAll({
        'OEBPS/Images/color.png': _png,
        'OEBPS/Images/in line.png': _png,
      }),
    );
    final (info, texts) = await convert(path);

    expect(info.chapters.map((c) => c.title), ['第一章']);
    expect(texts, [
      '<img src="OEBPS/Images/color.png">\n第一章\n前文\n'
          '<img src="OEBPS/Images/in line.png">\n後文\n'
          '<img src="OEBPS/Images/color.png">',
    ]);
    final images = Directory(
      p.join(dir.path, 'out', BookIllustrationStorage.folderName),
    );
    expect(images.listSync().map((f) => p.basename(f.path)).toSet(), {
      BookIllustrationStorage.fileNameFor('OEBPS/Images/color.png'),
      BookIllustrationStorage.fileNameFor('OEBPS/Images/in line.png'),
    });
  });

  group('插圖只有完整的才算數', () {
    // 照 PNG 開頭、長度夠改一個位元組的合成圖。
    final picture = Uint8List.fromList([
      ..._png,
      for (var i = 0; i < 200; i++) i,
    ]);
    Map<String, Object> book() => _simple(
      {'one.xhtml': _xhtml('<p>前文</p><img src="art.png"/>')},
      [('第一章', 'one.xhtml')],
    )..['OEBPS/art.png'] = picture;
    File imageOf(String folder) => File(
      BookIllustrationStorage.pathFor(
        p.join(dir.path, folder, BookIllustrationStorage.folderName),
        'OEBPS/art.png',
      ),
    );

    for (final (name, damaged) in [
      ('只寫到一半的圖', picture.sublist(0, 3)),
      ('一樣長但內容壞掉的圖', Uint8List.fromList([...picture]..last ^= 1)),
      ('空的圖檔', Uint8List(0)),
    ]) {
      test('$name，再轉一次時補成完整的', () async {
        final path = await write('art.epub', book());
        imageOf('out')
          ..createSync(recursive: true)
          ..writeAsBytesSync(damaged);
        await convert(path);
        expect(imageOf('out').readAsBytesSync(), picture);
      });
    }

    test('EPUB 裡的圖自己就壞了：字照樣轉好，壞圖不寫、也不蓋掉原本的圖', () async {
      final path = await write(
        'bad.epub',
        book(),
        patch: (bytes) =>
            patchZipEntry(bytes, 'OEBPS/art.png', corruptCrc: true),
      );
      final (_, texts) = await convert(path);
      expect(texts.single, contains('前文'));
      expect(imageOf('out').existsSync(), isFalse);

      imageOf('out').writeAsBytesSync([1, 2, 3]);
      await convert(path);
      expect(imageOf('out').readAsBytesSync(), [1, 2, 3]);
    });

    test('寫圖途中被關掉：留下的暫存清得掉，沒人用的書本資料夾也照樣回收', () async {
      final gone = Book(bookUrl: 'gone', origin: 'local');
      final assets = await AppStoragePaths.bookAssetDir(bookStorageKey(gone));
      await assets.create(recursive: true);
      final path = await write('art.epub', book());

      // 轉檔時每一個寫過的檔名，都可能是被關掉時留下的那一個。
      final seen = <String>{};
      final watching = assets
          .watch(recursive: false)
          .listen(
            (event) => seen.add(p.relative(event.path, from: assets.path)),
          );
      final images = Directory(
        p.join(assets.path, BookIllustrationStorage.folderName),
      )..createSync();
      final watchingImages = images.watch().listen(
        (event) => seen.add(p.relative(event.path, from: assets.path)),
      );
      await EpubParser.convert(path, p.join(assets.path, 'epub-text.txt'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await watching.cancel();
      await watchingImages.cancel();
      final target = p.join(
        BookIllustrationStorage.folderName,
        BookIllustrationStorage.fileNameFor('OEBPS/art.png'),
      );
      final leftovers = seen.difference({
        'epub-text.txt',
        'epub-chapters.json',
        BookIllustrationStorage.folderName,
        target,
      });
      // 正文、章節清單、插圖各先寫在別的名字，再換上。
      expect(leftovers.where((name) => name.endsWith('.tmp')), hasLength(3));

      await assets.delete(recursive: true);
      for (final name in leftovers) {
        final file = File(p.join(assets.path, name));
        await file.create(recursive: true);
      }
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final cleanup = BookAssetCleanup(db.bookDao);
      final later = DateTime.now().add(const Duration(days: 2));
      await cleanup.sweep(now: later);
      await cleanup.sweep(now: later);
      expect(await assets.exists(), isFalse);
    }, skip: !Platform.isLinux);

    test('八個工作同時轉同一本：圖都完整，不留暫存', () async {
      final path = await write('art.epub', book());
      final textPath = p.join(dir.path, 'out', 'epub-text.txt');
      imageOf('out')
        ..createSync(recursive: true)
        ..writeAsBytesSync(picture.sublist(0, 3));
      await Future.wait([
        for (var i = 0; i < 8; i++) EpubParser.convert(path, textPath),
      ]);
      expect(imageOf('out').readAsBytesSync(), picture);
      expect(
        Directory(p.join(dir.path, 'out'))
            .listSync(recursive: true)
            .where((entry) => entry.path.endsWith('.tmp')),
        isEmpty,
      );
    });
  });

  test('封面那張圖不放進正文', () async {
    final (_, texts) = await convert(
      await write(
        'cover-in-text.epub',
        _epub3()
          ..['OEBPS/Text/a.xhtml'] = _xhtml(
            '<h1>第一章 起點</h1><img src="../images/c%201.png"/><p>正文</p>',
          ),
      ),
    );
    expect(texts[1], '第一章 起點\n正文');
  });

  test('轉法改過的舊文字，開書時重轉、換上新的章節範圍', () async {
    final path = await write('old.epub', _epub3());
    final result = (await LocalBookService().importBook(path))!;
    final textPath = await LocalBookService.epubTextPath(result.book);
    final ranges = EpubParser.readChapters(textPath);
    expect(ranges, [
      for (final c in result.chapters)
        (title: c.title, start: c.start!, end: c.end!, isVolume: c.isVolume),
    ]);
    expect(await LocalBookService().currentEpubChapters(result.book), ranges);

    // 舊版轉出來的：沒有章節範圍檔。
    await File(EpubParser.chaptersPathFor(textPath)).delete();
    expect(EpubParser.readChapters(textPath), isNull);
    expect(await LocalBookService().currentEpubChapters(result.book), ranges);
    expect(EpubParser.readChapters(textPath), ranges);
    expect(LocalBookService.chaptersMatch(result.chapters, ranges!), isTrue);
    expect(
      LocalBookService.chaptersMatch(
        [...result.chapters]..last = (result.chapters.last..end = 1),
        ranges,
      ),
      isFalse,
    );
  });

  test('帶著舊目錄開書（書籍詳情傳進來的）也先對轉法版本，讀章前換上新範圍', () async {
    final path = await write('stale.epub', _epub3());
    final result = (await LocalBookService().importBook(path))!;
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    // 舊版轉出來的範圍：最後一章的結尾對不上現在的文字檔。
    final stale = [for (final c in result.chapters) c.copyWith()]
      ..last.end = result.chapters.last.end! - 1;
    await db.chapterDao.insertChapters(stale);
    final repository = ReaderChapterRepository(
      book: result.book,
      initialChapters: stale,
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      contentDao: db.readerChapterContentDao,
    );

    final chapters = await repository.ensureChapters();

    expect(chapters.last.end, result.chapters.last.end);
    expect(
      (await db.chapterDao.getByBook(result.book.bookUrl)).last.end,
      result.chapters.last.end,
    );
  });

  test('同一檔的錨點：不讀的標籤裡、終點在起點前、同名的錨點', () async {
    final path = await write(
      'anchors.epub',
      _simple(
        {
          'one.xhtml': _xhtml(
            '<div><p id="a">甲<b id="b">乙</b>丙</p></div>'
            '<svg><g id="c"></g></svg><p>丁</p>'
            '<svg><g id="d"></g></svg><p id="d">戊</p><p id="e">己</p>'
            '<p id="a">庚</p>',
          ),
        },
        [
          ('一', 'one.xhtml#a'),
          ('二', 'one.xhtml#b'),
          ('三', 'one.xhtml#d'),
          ('四', 'one.xhtml#a'),
          ('五', 'one.xhtml#c'),
          ('六', 'one.xhtml#e'),
        ],
      ),
    );
    final (info, texts) = await convert(path);
    expect(
      [for (final (i, c) in info.chapters.indexed) (c.title, texts[i])],
      [('一', '甲'), ('二', '乙丙\n丁'), ('四', '甲乙丙\n丁\n戊\n己\n庚'), ('六', '己\n庚')],
    );
  });

  test('EPUB 2 讀 NCX 巢狀目錄，卷名頁是分卷', () async {
    final (info, texts) = await convert(await write('book2.epub', _epub2()));

    expect(info.title, '二版書');
    expect(info.author, isNull);
    expect(info.coverExtension, '.jpg');
    expect(info.chapters.map((c) => c.title), ['第一卷', '第一章']);
    expect(info.chapters.map((c) => c.isVolume), [true, false]);
    expect(texts, ['第一卷', '第一章\n正文。']);
  });

  /// 改成舊轉法（textVersion 2）轉好的樣子，傳回它的目錄：沒有只有卷名的
  /// 分卷。
  Future<List<BookChapter>> asConvertedBefore(
    LocalBookImportResult result,
  ) async {
    final chaptersFile = File(
      EpubParser.chaptersPathFor(
        await LocalBookService.epubTextPath(result.book),
      ),
    );
    final json = jsonDecode(await chaptersFile.readAsString()) as Map;
    await chaptersFile.writeAsString(jsonEncode({...json, 'version': 2}));
    return [
      for (final (i, c) in result.chapters.skip(1).indexed)
        c.copyWith(index: i, url: '${result.book.bookUrl}#$i'),
    ];
  }

  test('舊轉法的書開書時重轉多出分卷，閱讀位置照章名留在同一章', () async {
    final path = await write('old-volumes.epub', _volumes());
    final result = (await LocalBookService().importBook(path))!;
    // 目錄只有兩章，讀到第二章。
    final old = await asConvertedBefore(result);
    final book = result.book
      ..chapterIndex = 1
      ..durChapterTitle = '第二章'
      ..totalChapterNum = 2;
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.bookDao.upsert(book);
    await db.chapterDao.insertChapters(old);
    final repository = ReaderChapterRepository(
      book: book,
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      contentDao: db.readerChapterContentDao,
    );

    final chapters = await repository.ensureChapters();

    expect(chapters.map((c) => c.title), ['第一卷', '第一章', '第二章']);
    final refresh = repository.takeLocationRefresh()!;
    expect(refresh.byPosition, isFalse);
    expect(
      refresh
          .map(const ReaderLocation(chapterIndex: 1, charOffset: 0))
          .chapterIndex,
      2,
    );
    // 只對一次：之後拿到的已經是新目錄的位置。
    expect(repository.takeLocationRefresh(), isNull);
    final stored = (await db.bookDao.getByUrl(book.bookUrl))!;
    expect(stored.chapterIndex, 2);
    expect(stored.durChapterTitle, '第二章');
    expect(stored.totalChapterNum, 3);
    expect(
      (await db.chapterDao.getByBook(book.bookUrl)).map((c) => c.isVolume),
      [true, false, false],
    );
  });

  test('重轉的期間書被移出書架：不把書寫回去', () async {
    final path = await write('removed-volumes.epub', _volumes());
    final result = (await LocalBookService().importBook(path))!;
    final old = await asConvertedBefore(result);
    final book = result.book
      ..chapterIndex = 1
      ..durChapterTitle = '第二章'
      ..totalChapterNum = 2;
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    // 匯出拿著的書在重轉時已被移除（別台同步刪除）。

    await LocalBookService().syncEpubChapters(
      book,
      old,
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
    );

    expect(await db.bookDao.getByUrl(book.bookUrl), isNull);
    expect(await db.chapterDao.getByBook(book.bookUrl), isEmpty);
  });

  test('轉好的文字不見時重轉，舊目錄的章照章名讀新範圍', () async {
    final path = await write('lost-volumes.epub', _volumes());
    final result = (await LocalBookService().importBook(path))!;
    await File(await LocalBookService.epubTextPath(result.book)).delete();
    // 舊轉法的目錄：沒有分卷，第一章是第 0 個、範圍是新轉法裡卷名的位置。
    final first = result.chapters[1].copyWith(
      index: 0,
      start: result.chapters[0].start,
      end: result.chapters[0].end,
    );

    expect(await LocalBookService().getContent(result.book, first), '第一章\n甲');
  });

  test('轉好的文字不見時不開書直接匯出全書，每一章都是自己的字', () async {
    final path = await write('lost-export.epub', _volumes());
    final result = (await LocalBookService().importBook(path))!;
    await File(await LocalBookService.epubTextPath(result.book)).delete();
    // 舊轉法的目錄：沒有分卷，範圍照舊轉法、各差一章。
    final old = [
      for (final (i, c) in result.chapters.skip(1).indexed)
        c.copyWith(
          index: i,
          url: '${result.book.bookUrl}#$i',
          start: result.chapters[i].start,
          end: result.chapters[i].end,
        ),
    ];
    final book = result.book
      ..isInBookshelf = true
      ..chapterIndex = 1
      ..durChapterTitle = '第二章'
      ..totalChapterNum = 2;
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.bookDao.upsert(book);
    await db.chapterDao.insertChapters(old);
    await GetIt.instance.reset();
    GetIt.instance
      ..registerSingleton<BookDao>(db.bookDao)
      ..registerSingleton<ChapterDao>(db.chapterDao)
      ..registerSingleton<BookSourceDao>(db.bookSourceDao)
      ..registerSingleton<ReaderChapterContentDao>(db.readerChapterContentDao);
    addTearDown(GetIt.instance.reset);
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          share,
          (_) async => 'dev.fluttercommunity.plus/share/unavailable',
        );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(share, null),
    );

    await ExportBookService().exportToTxt(
      book,
      present: (chapter, raw) async => (title: chapter.title, text: raw),
    );

    final exported = await (await AppStoragePaths.shareExportFile('分卷之書.txt'))
        .readAsString();
    expect(exported, contains('第二章\n乙'));
    expect('甲'.allMatches(exported), hasLength(1));
    expect((await db.chapterDao.getByBook(book.bookUrl)).map((c) => c.title), [
      '第一卷',
      '第一章',
      '第二章',
    ]);
    final stored = (await db.bookDao.getByUrl(book.bookUrl))!;
    expect(stored.chapterIndex, 2);
    expect(stored.totalChapterNum, 3);
  });

  test('卷名和第一章指向同一個檔案時，正文只出現一次', () async {
    final (info, texts) = await convert(
      await write(
        'volume.epub',
        _simple(
          {'c1.xhtml': _xhtml('<p>甲</p>')},
          [('第一卷', 'c1.xhtml'), ('第一章', 'c1.xhtml')],
        ),
      ),
    );

    expect(info.chapters.map((c) => c.title), ['第一章']);
    expect(texts, ['甲']);
  });

  test('只差大小寫的兩個檔案各是各的', () async {
    final (_, texts) = await convert(
      await write(
        'case.epub',
        _simple(
          {'x.xhtml': _xhtml('<p>甲</p>'), 'X.xhtml': _xhtml('<p>乙</p>')},
          [('一', 'x.xhtml'), ('二', 'X.xhtml')],
        ),
      ),
    );

    expect(texts, ['甲', '乙']);
  });

  test('UTF-16 的檔案、屬性值裡有 > 的自閉標籤照樣讀出正文', () async {
    final (_, texts) = await convert(
      await write(
        'utf16.epub',
        _simple(
          {
            'c1.xhtml': _utf16le(
              _xhtml('<script src="a.js" data-note="1 > 0"/><p>甲</p>')
                  .replaceFirst('encoding="utf-8"', 'encoding="UTF-16"'),
            ),
          },
          [('一', 'c1.xhtml')],
        ),
      ),
    );

    expect(texts, ['甲']);
  });

  test('沒有目錄時一個檔案一章，章名取第一個標題', () async {
    final (info, texts) = await convert(await write('notoc.epub', _noToc()));

    expect(info.chapters.map((c) => c.title), ['序章', '第 2 章']);
    expect(texts, ['序章\n甲', '乙']);
  });

  test('多檔 EPUB 沒有可用目錄時逐檔取標題，略過空檔也照原本的檔案編號', () async {
    final docs = {
      for (var i = 0; i < 100; i++)
        '$i.xhtml': _xhtml(switch (i % 4) {
          0 => '<h3>標題 $i</h3><p>內容 $i</p>',
          1 => '<p>內容 $i</p>',
          2 => '<p> </p>',
          _ => '<p>內文 $i</p>',
        }, title: i % 4 == 3 ? '' : '檔名 $i'),
    };
    final path = await write(
      'many.epub',
      _simple(docs, [('不存在', 'missing.xhtml')]),
    );
    final (info, texts) = await convert(path);
    expect(info.chapters.map((chapter) => chapter.title), [
      for (var i = 0; i < 100; i += 4) ...[
        '標題 $i',
        '檔名 ${i + 1}',
        '第 ${i + 4} 章',
      ],
    ]);
    expect(texts, [
      for (var i = 0; i < 100; i += 4) ...[
        '標題 $i\n內容 $i',
        '內容 ${i + 1}',
        '內文 ${i + 3}',
      ],
    ]);
  });

  test('多檔 EPUB 還沒讀到章末就陸續寫出完整段落，長卷只有第一段是分卷', () {
    final temp = File(p.join(dir.path, 'partial.txt'));
    final writer = EpubChapterWriter(temp);
    addTearDown(writer.close);
    final line = '字' * 999;
    final partBytes = utf8.encode('$line\n' * 30).length + 1;
    for (var i = 1; i <= 120; i++) {
      writer.add(line);
      // 整條目錄到最後才知道章名，達到門檻時先寫可確定的部分。
      if (i == 60) expect(temp.lengthSync(), partBytes);
      if (i == 120) expect(temp.lengthSync(), partBytes * 3);
    }
    writer.finishRange('卷首', isVolume: true);
    final chapters = writer.finishBook();
    expect(chapters.map((c) => c.title), [
      '卷首 (1)',
      '卷首 (2)',
      '卷首 (3)',
      '卷首 (4)',
    ]);
    expect(chapters.map((c) => c.isVolume), [true, false, false, false]);
    expect(chapters.last.end + 1, temp.lengthSync());
  });

  test('多檔 EPUB 前言的標題很晚才出現，跨檔長章與原來的切點和位元組範圍一致', () async {
    final lines = [
      for (var i = 0; i < 220; i++)
        switch (i) {
          71 => '第一回 起程 (1)',
          188 => '第二章 轉折',
          192 => '第三章 結尾',
          _ => '${'甲' * 991}😀段落$i',
        },
    ];
    final docs = {
      for (final (i, line) in lines.indexed)
        '$i.xhtml': _xhtml('<p>$line</p>', title: i == 160 ? '卷首' : ''),
      'end.xhtml': _xhtml('<p>最後一行</p><h1 id="end">尾聲</h1><p>完</p>'),
    };
    final path = await write(
      'preface.epub',
      _simple(docs, [('後記', 'end.xhtml#end')]),
    );
    final (info, texts) = await convert(path);

    final plain = [...lines, '最後一行'].join('\n');
    final spans = TxtParser.splitEpubChapter(plain, '卷首');
    final expected = [
      for (final span in spans) plain.substring(span.start, span.end),
      '尾聲\n完',
    ];
    expect(texts, expected);
    expect(info.chapters.map((c) => c.title), [
      ...spans.map((s) => s.title),
      '後記',
    ]);
    var offset = 0;
    for (final (i, chapter) in info.chapters.indexed) {
      expect(chapter.start, offset);
      offset += utf8.encode(expected[i]).length;
      expect(chapter.end, offset);
      offset++;
    }
    final textPath = p.join(dir.path, 'out', 'text.txt');
    expect(EpubParser.readChapters(textPath), info.chapters);
    expect(await File(textPath).readAsString(), '${expected.join('\n')}\n');
  });

  test('多檔 EPUB 同一條目錄跨過插圖、表情與章名時，切點前的圖仍歸前一段', () async {
    const tag = '<img src="art.png"/>';
    const marker = '<img src="OEBPS/art.png">';
    final lead = '甲' * 29998;
    final body = '乙' * 29998;
    final path = await write(
      'images.epub',
      _simple(
        {
          'color.xhtml': _xhtml(tag),
          'first.xhtml': _xhtml('<p>$lead😀$tag丙</p>'),
          'body.xhtml': _xhtml('<p>$body</p>'),
          'blank.xhtml': _xhtml('<p> </p>'),
          'picture.xhtml': _xhtml(tag),
          'heading.xhtml': _xhtml('<p>第$tag一回 章名</p>'),
          'text.xhtml': _xhtml('<p>正文</p>'),
          'last.xhtml': _xhtml(tag),
        },
        [('彩頁', 'color.xhtml'), ('合訂', 'first.xhtml'), ('附圖', 'last.xhtml')],
      )..['OEBPS/art.png'] = _png,
    );
    final (info, texts) = await convert(path);
    expect(info.chapters.map((c) => c.title), [
      '合訂 (1)',
      '合訂 (2)',
      '合訂 (3)',
      '第一回 章名',
    ]);
    expect(texts, [
      '$marker\n$lead😀$marker',
      '丙\n$body',
      '\n$marker',
      '\n第$marker一回 章名\n正文\n$marker',
    ]);
  });

  test('多檔 EPUB 去圖和頭尾空白後剛好五萬字，保持原章與圖頁', () async {
    const tag = '<img src="art.png"/>';
    const marker = '<img src="OEBPS/art.png">';
    final a = '甲' * 24999;
    final b = '乙' * 25000;
    final path = await write(
      'exact.epub',
      _simple(
        {
          'color.xhtml': _xhtml(tag),
          'a.xhtml': _xhtml('<p>$tag</p><p>$a</p>'),
          'b.xhtml': _xhtml('<p>$b</p><p>$tag</p>'),
        },
        [('彩頁', 'color.xhtml'), ('合訂', 'a.xhtml')],
      )..['OEBPS/art.png'] = _png,
    );
    final (info, texts) = await convert(path);
    expect(info.chapters.single.title, '合訂');
    expect(texts.single, '$marker\n$marker\n$a\n$b\n$marker');
  });

  test('多檔 EPUB 長章認章名時略過圖檔路徑裡的換行，保留規則不認的空白', () async {
    final text = 'a' * 25000;
    final path = await write(
      'breaks.epub',
      _simple(
        {
          'a.xhtml': _xhtml('<p>$text</p><p><img src="a.png"/>\u0085第一章</p>'),
          'b.xhtml': _xhtml('<p><img src="b%0Ac.png"/>第二章</p>'),
          'c.xhtml': _xhtml(
            '<p><img src="d%E2%80%A8e.png"/>第三章</p><p>$text</p>',
          ),
        },
        [('合訂', 'a.xhtml')],
      )..addAll({
        'OEBPS/a.png': _png,
        'OEBPS/b\nc.png': _png,
        'OEBPS/d\u2028e.png': _png,
      }),
    );
    final (info, texts) = await convert(path);
    expect(info.chapters.map((c) => c.title), ['合訂', '第二章', '第三章']);
    expect(texts, [
      '$text\n<img src="OEBPS/a.png">\u0085第一章\n<img src="OEBPS/b\nc.png">',
      '第二章\n<img src="OEBPS/d\u2028e.png">',
      '第三章\n$text',
    ]);
  });

  test('多檔 EPUB 大量圖頁在短章前、長章中與書末都保持原順序', () async {
    final image = '${'a' * 120}.png';
    final page = _xhtml('<p>${'<img src="$image"/>' * 24}</p>');
    final line = '<img src="OEBPS/$image">' * 24;
    final pictures = List.filled(40, line).join('\n');
    final text = '字' * 29999;
    final path = await write(
      'many-images.epub',
      _simple(
        {
          for (var i = 0; i < 40; i++) 'color$i.xhtml': page,
          'a.xhtml': _xhtml('<p>開頭</p>'),
          'b.xhtml': _xhtml('<p>$text</p><p>$text</p>'),
          for (var i = 0; i < 40; i++) 'mid$i.xhtml': page,
          'c.xhtml': _xhtml('<p>第二回</p><p>末段</p>'),
          for (var i = 0; i < 40; i++) 'end$i.xhtml': page,
        },
        [
          ('插圖', 'color0.xhtml'),
          ('短章', 'a.xhtml'),
          ('長章', 'b.xhtml'),
          ('尾圖', 'end0.xhtml'),
        ],
      )..['OEBPS/$image'] = _png,
    );
    final (info, texts) = await convert(path);
    expect(info.chapters.map((c) => c.title), [
      '短章',
      '長章 (1)',
      '長章 (2)',
      '第二回',
    ]);
    expect(texts, [
      '$pictures\n開頭',
      '$text\n',
      '$text\n$line',
      '${pictures.substring(line.length)}\n第二回\n末段\n$pictures',
    ]);
    expect(
      Directory(p.join(dir.path, 'out'))
          .listSync()
          .where((f) => f.path.endsWith('.tmp')),
      isEmpty,
    );
  });

  test('多檔 EPUB 轉到最後一個檔才超限，保留舊文字與索引並清掉這次的暫存', () async {
    final good = await write('good.epub', _noToc());
    final (old, _) = await convert(good);
    final out = Directory(p.join(dir.path, 'out'));
    final file = File(p.join(out.path, 'text.txt'));
    final before = await file.readAsBytes();
    final bad = await write(
      'partial.epub',
      _simple(
        {
          for (var i = 0; i < 8; i++)
            '$i.xhtml': _xhtml('<p>${'a' * 9000}</p>'),
          'end.xhtml': _xhtml('<p>${'b' * 20000}</p>'),
        },
        [('合訂', '0.xhtml')],
      ),
      patch: (bytes) =>
          patchZipEntry(bytes, 'OEBPS/end.xhtml', uncompressedSize: 10),
    );
    await expectLater(
      EpubParser.convert(
        bad,
        file.path,
        limits: const ArchiveLimit(
          maxEntryBytes: 12000,
          maxTotalBytes: 1 << 20,
        ),
      ),
      throwsA(
        isA<EpubFormatException>().having(
          (e) => e.message,
          'message',
          contains('end.xhtml'),
        ),
      ),
    );
    expect(await file.readAsBytes(), before);
    expect(EpubParser.readChapters(file.path), old.chapters);
    expect(out.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
  });

  test('多檔 EPUB 兩次轉換交錯，一次在圖頁後失敗不會動到另一次的成品', () async {
    final image = '${'a' * 120}.png';
    final page = _xhtml('<p>${'<img src="$image"/>' * 24}</p>');
    final docs = {for (var i = 0; i < 40; i++) '$i.xhtml': page};
    final bad = await write(
      'bad.epub',
      _simple({...docs, 'end.xhtml': _xhtml('<p>${'x' * 20000}</p>')}, [])
        ..['OEBPS/$image'] = _png,
      patch: (bytes) =>
          patchZipEntry(bytes, 'OEBPS/end.xhtml', uncompressedSize: 10),
    );
    final good = await write(
      'valid.epub',
      _simple({...docs, 'end.xhtml': _xhtml('<p>完成</p>')}, [])
        ..['OEBPS/$image'] = _png,
    );
    final out = Directory(p.join(dir.path, 'out'));
    final file = File(p.join(out.path, 'text.txt'));
    final failure = expectLater(
      EpubParser.convert(
        bad,
        file.path,
        limits: const ArchiveLimit(
          maxEntryBytes: 12000,
          maxTotalBytes: 1 << 20,
        ),
      ),
      throwsA(
        isA<EpubFormatException>().having(
          (e) => e.message,
          'message',
          contains('end.xhtml'),
        ),
      ),
    );
    final info = await EpubParser.convert(good, file.path);
    await failure;
    expect(info.chapters.single.title, '第 41 章');
    expect(EpubParser.readChapters(file.path), info.chapters);
    final line = '<img src="OEBPS/$image">' * 24;
    expect(await file.readAsString(), '${'$line\n' * 40}完成\n');
    expect(out.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
  });

  test('目錄太粗、一章超過五萬字時照 TXT 的章名規則再切', () async {
    final (info, texts) = await convert(
      await write('coarse.epub', _coarseToc()),
    );

    expect(info.chapters.map((c) => c.title), ['封面', '第一回 甲', '第二回 乙']);
    expect(texts[0].trim(), '本書由某站整理');
    expect(texts[1], startsWith('第一回 甲\n字'));
    expect(texts[2], startsWith('第二回 乙\n字'));
  });

  test('超過五萬字的章照拿掉插圖後的字切：標記不被切開，切點和沒有圖時一樣', () async {
    final path = await write(
      'long-picture.epub',
      _simple(
        {
          'Text/one.xhtml': _xhtml(
            '<p>${'字' * 29998}<img src="../Images/a.png"/>${'字' * 30002}</p>',
          ),
        },
        [('第一章', 'Text/one.xhtml')],
      )..['OEBPS/Images/a.png'] = _png,
    );
    final (info, texts) = await convert(path);

    final marker = RegExp(r'<img src="[^"]*">');
    expect(info.chapters.map((c) => c.title), ['第一章 (1)', '第一章 (2)']);
    expect(texts.join().split('<img').length - 1, 1);
    expect(texts.map((t) => marker.allMatches(t).length).toList(), [1, 0]);
    // 第一塊拿掉標記後正好三萬字，和沒有插圖時切在同一個地方。
    expect(texts[0].replaceAll(marker, '').length, 30000);
  });

  test('超過五萬字、有分段的章照字數切，不找換行、不照 TXT 的新規則（textVersion 2 的切法）', () async {
    // 轉好的文字檔不見時會重轉：切法一變，資料庫裡的章節與閱讀位置就對不上。
    final paragraphs = [
      for (var i = 0; i < 70; i += 1)
        if (i == 20)
          '<p>序章</p>'
        else if (i == 40)
          '<p>Chapter 1 Start</p>'
        else
          '<p>${'字' * 999}</p>',
    ].join();
    final path = await write(
      'long-paragraphs.epub',
      _simple(
        {'Text/one.xhtml': _xhtml(paragraphs)},
        [('第一章', 'Text/one.xhtml')],
      ),
    );
    final (info, texts) = await convert(path);

    expect(info.chapters.map((c) => c.title), [
      '第一章 (1)',
      '第一章 (2)',
      '第一章 (3)',
    ]);
    expect(texts[0].length, 30000);
    expect(texts[1].length, 30000);
  });

  test('不是 EPUB 的檔案給使用者看得懂的錯誤', () async {
    final file = File(p.join(dir.path, 'broken.epub'));
    await file.writeAsString('not a zip');
    await expectLater(
      EpubParser.convert(file.path, p.join(dir.path, 'broken.txt')),
      throwsA(
        isA<EpubFormatException>().having(
          (e) => e.message,
          'message',
          'EPUB 檔案損壞或格式不對',
        ),
      ),
    );
  });

  test('解開後超過總量：這本書失敗並說出原因', () async {
    final path = await write('too-big.epub', _noToc());
    await expectLater(
      EpubParser.convert(
        path,
        p.join(dir.path, 'too-big.txt'),
        limits: const ArchiveLimit(maxTotalBytes: 512, maxEntryBytes: 512),
      ),
      throwsA(
        isA<EpubFormatException>().having(
          (e) => e.message,
          'message',
          allOf(contains('解開後超過上限'), contains('上限')),
        ),
      ),
    );
  });

  test('解開後是原檔幾百倍：這本書失敗並說出倍數', () async {
    final path = await write(
      'bomb.epub',
      _simple(
        {'Text/one.xhtml': _xhtml('<p>${'字' * 200000}</p>')},
        [('第一章', 'Text/one.xhtml')],
      ),
    );
    await expectLater(
      EpubParser.convert(
        path,
        p.join(dir.path, 'bomb.txt'),
        limits: const ArchiveLimit(
          maxTotalBytes: 8 << 20,
          maxEntryBytes: 8 << 20,
          maxExpansionRatio: 2,
        ),
      ),
      throwsA(
        isA<EpubFormatException>().having(
          (e) => e.message,
          'message',
          allOf(contains('倍'), contains('上限')),
        ),
      ),
    );
  });

  test('解開後超過上限只讓那本書失敗，別本照樣轉', () async {
    final bad = await write('bomb-book.epub', _noToc());
    final good = await write('good-book.epub', _epub3());

    await expectLater(
      EpubParser.convert(
        bad,
        p.join(dir.path, 'bomb-book.txt'),
        limits: const ArchiveLimit(maxTotalBytes: 512, maxEntryBytes: 512),
      ),
      throwsA(isA<EpubFormatException>()),
    );
    final (info, _) = await convert(good);
    expect(info.title, '測試之書');
  });

  test('表頭謊報單一檔案的大小時，照實際解開的量擋', () async {
    final path = await write(
      'lying.epub',
      _simple(
        {'Text/one.xhtml': _xhtml('<p>${'字' * 3000}</p>')},
        [('第一章', 'Text/one.xhtml')],
      ),
      patch: (bytes) =>
          patchZipEntry(bytes, 'OEBPS/Text/one.xhtml', uncompressedSize: 10),
    );
    await expectLater(
      EpubParser.convert(
        path,
        p.join(dir.path, 'lying.txt'),
        limits: const ArchiveLimit(maxTotalBytes: 1 << 20, maxEntryBytes: 1024),
      ),
      throwsA(
        isA<EpubFormatException>().having(
          (e) => e.message,
          'message',
          allOf(contains('Text/one.xhtml'), contains('上限')),
        ),
      ),
    );
  });

  test('symlink 項目跳過：表頭寫得再大也不影響正常轉檔', () async {
    final path = await write(
      'symlink.epub',
      _simple(
        {'Text/one.xhtml': _xhtml('<p>正文。</p>')},
        [('第一章', 'Text/one.xhtml')],
      )..['OEBPS/link.png'] = Uint8List(32 * 1024),
      patch: (bytes) => patchZipEntry(
        bytes,
        'OEBPS/link.png',
        symlink: true,
        uncompressedSize: 100 * 1024 * 1024,
      ),
    );
    final (info, texts) = await convertWithLimits(
      path,
      const ArchiveLimit(maxTotalBytes: 1 << 20, maxEntryBytes: 1024),
    );

    expect(info.chapters.map((c) => c.title), ['第一章']);
    expect(texts, ['正文。']);
  });

  test('接近實測最大值的大書照常轉檔', () async {
    final (info, _) = await convertWithLimits(
      await write('large.epub', _largeEpub()),
      ArchiveLimits.epub,
      folder: 'large',
    );

    expect(info.chapters.length, 100);
    expect(
      Directory(p.join(dir.path, 'large', BookIllustrationStorage.folderName))
          .listSync()
          .length,
      100,
    );
  });

  test('更新成新版的 EPUB：同一個路徑的插圖換成新圖；換到一半被關掉時退回舊圖', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    addTearDown(() => LocalBookService.debugUpdateStep = null);
    final oldPng = Uint8List.fromList([..._png, 1]);
    final newPng = Uint8List.fromList([..._png, 2]);
    Map<String, Object> edition(String text, Uint8List png) => _simple(
      {
        'Text/one.xhtml': _xhtml(
          '<h1>第一章</h1><p>$text</p><p><img src="../Images/a.png"/></p>',
        ),
      },
      [('第一章', 'Text/one.xhtml')],
    )..['OEBPS/Images/a.png'] = png;
    Future<String> pick(Map<String, Object> entries) async {
      final picked = Directory(p.join(dir.path, 'picked'))..createSync();
      final archive = Archive();
      entries.forEach((path, content) {
        archive.addFile(
          ArchiveFile.bytes(
            path,
            content is String ? utf8.encode(content) : content as List<int>,
          ),
        );
      });
      final file = File(p.join(picked.path, '插圖.epub'));
      await file.writeAsBytes(ZipEncoder().encodeBytes(archive));
      return file.path;
    }

    final book = (await LocalBookService().addToShelf(
      await pick(edition('舊版', oldPng)),
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
    ))!;
    final image = File(
      BookIllustrationStorage.pathFor(
        p.join(
          p.dirname(await LocalBookService.epubTextPath(book)),
          BookIllustrationStorage.folderName,
        ),
        'OEBPS/Images/a.png',
      ),
    );
    expect(await image.readAsBytes(), oldPng);
    Future<String> firstChapter() async => LocalBookService().getContent(
      (await db.bookDao.getByUrl(book.bookUrl))!,
      (await db.chapterDao.getByBook(book.bookUrl)).first,
    );

    LocalBookService.debugUpdateStep = (step) async {
      if (step == 'swapped') throw LocalBookUpdateInterrupted();
    };
    await expectLater(
      LocalBookService().addToShelf(
        await pick(edition('新版', newPng)),
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
        askUpdate: (_) async => true,
      ),
      throwsA(isA<LocalBookUpdateInterrupted>()),
    );
    LocalBookService.debugUpdateStep = null;
    await LocalBookService.recoverInterruptedUpdates(db.bookDao);
    expect(await image.readAsBytes(), oldPng);
    expect(await firstChapter(), contains('舊版'));

    await LocalBookService().addToShelf(
      await pick(edition('新版', newPng)),
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      askUpdate: (_) async => true,
    );
    expect(await image.readAsBytes(), newPng);
    expect(await firstChapter(), contains('新版'));
  });

  for (final closed in [true, false]) {
    final how = closed ? '被關掉' : '失敗';
    test('舊版沒有插圖、更新到一半$how：新版的插圖不留', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(() => LocalBookService.debugUpdateStep = null);
      Future<Book?> add(String name, String image) async {
        final picked = File(p.join(dir.path, name, '插圖.epub'));
        await picked.parent.create();
        final entries = _simple(
          {'Text/one.xhtml': _xhtml('<h1>第一章</h1><p>$name</p>$image')},
          [('第一章', 'Text/one.xhtml')],
        );
        if (image.isNotEmpty) entries['OEBPS/Images/a.png'] = _png;
        await picked.writeAsBytes(_zip(entries));
        return LocalBookService().addToShelf(
          picked.path,
          bookDao: db.bookDao,
          chapterDao: db.chapterDao,
          askUpdate: (_) async => true,
        );
      }

      final book = (await add('舊版', ''))!;
      final assets = Directory(
        p.dirname(await LocalBookService.epubTextPath(book)),
      );
      List<String> files() =>
          [for (final file in assets.listSync()) p.basename(file.path)]..sort();
      final before = files();
      LocalBookService.debugUpdateStep = (step) async {
        if (step != 'swapped') return;
        expect(files(), contains(BookIllustrationStorage.folderName));
        throw closed
            ? LocalBookUpdateInterrupted()
            : const FileSystemException('空間不足');
      };
      await expectLater(
        add('新版', '<p><img src="../Images/a.png"/></p>'),
        throwsA(
          closed
              ? isA<LocalBookUpdateInterrupted>()
              : isA<FileSystemException>(),
        ),
      );
      LocalBookService.debugUpdateStep = null;
      await LocalBookService.recoverInterruptedUpdates(db.bookDao);

      expect(files(), before);
      expect(
        await LocalBookService().getContent(
          book,
          (await db.chapterDao.getByBook(book.bookUrl)).first,
        ),
        contains('舊版'),
      );
    });
  }

  test('LocalBookService 匯入 EPUB 後依章節索引讀出正文', () async {
    final path = await write('service.epub', _epub3());
    final result = await LocalBookService().importBook(path);

    expect(result, isNotNull);
    final book = result!.book;
    expect(book.bookUrl, 'local://$path');
    expect(book.name, '測試之書');
    expect(book.author, '某作者');
    expect(book.origin, 'local');
    expect(book.charset, 'utf-8');
    expect(result.cover, _png);
    expect(result.chapters, hasLength(4));
    final third = result.chapters[2];
    expect(third.url, '${book.bookUrl}#2');
    expect(await LocalBookService().getContent(book, third), '第二章 岔路\n岔路口。');
  });

  test('轉好的文字不見時從 EPUB 重新轉一次', () async {
    final path = await write('regen.epub', _epub3());
    final result = (await LocalBookService().importBook(path))!;
    await File(await LocalBookService.epubTextPath(result.book)).delete();

    expect(
      await LocalBookService().getContent(result.book, result.chapters.last),
      '第三章 遠方\n上半\n下半',
    );
  });

  test('章節索引缺失時回報要重新匯入', () async {
    final path = await write('missing.epub', _epub3());
    final book = Book(bookUrl: 'local://$path', origin: 'local');
    final result = await LocalBookService().importBook(path);
    final chapter = result!.chapters.first..start = null;

    await expectLater(
      LocalBookService().getContent(book, chapter),
      throwsA(
        isA<LocalBookContentException>().having(
          (e) => e.message,
          'message',
          '本地書索引缺失，請重新匯入',
        ),
      ),
    );
  });
}
