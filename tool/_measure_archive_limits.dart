// 一次性量測：合成典型 EPUB／CBZ／備份 ZIP 的大小與壓縮比。用完刪掉。
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';

Uint8List noise(int length, int seed) {
  final random = Random(seed);
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = random.nextInt(256);
  }
  return out;
}

Uint8List png(int width, int height, Uint8List payload) {
  final head = ByteData(33);
  const signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  for (var i = 0; i < signature.length; i++) {
    head.setUint8(i, signature[i]);
  }
  head.setUint32(8, 13);
  for (final (i, c) in 'IHDR'.codeUnits.indexed) {
    head.setUint8(12 + i, c);
  }
  head.setUint32(16, width);
  head.setUint32(20, height);
  return Uint8List.fromList([...head.buffer.asUint8List(), ...payload]);
}

String xhtml(String text) =>
    '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>章</title>
<link rel="stylesheet" href="../s.css"/></head><body>
<h1>第 ${text.length} 章</h1>
<p>${text.replaceAll('\n', '</p><p>')}</p>
</body></html>''';

final sample = File('test/fixtures/西游记.txt').readAsStringSync();

String textChunk(int chars) {
  final buffer = StringBuffer();
  while (buffer.length < chars) {
    buffer.write(sample);
  }
  return buffer.toString().substring(0, chars);
}

void report(String name, Archive archive) {
  final bytes = ZipEncoder().encode(archive);
  var raw = 0;
  var largest = 0;
  var largestName = '';
  for (final file in archive.files) {
    final size = file.size;
    raw += size;
    if (size > largest) {
      largest = size;
      largestName = file.name;
    }
  }
  stdout.writeln(
    '$name: ${archive.files.length} entries, zip ${(bytes.length / (1 << 20)).toStringAsFixed(1)} MiB, '
    'raw ${(raw / (1 << 20)).toStringAsFixed(1)} MiB, '
    'ratio ${(raw / bytes.length).toStringAsFixed(1)}x, '
    'largest $largestName ${(largest / (1 << 20)).toStringAsFixed(1)} MiB',
  );
}

Archive epub({
  required int chapters,
  required int chapterChars,
  required int images,
  required int imageBytes,
}) {
  final archive = Archive();
  void add(String name, List<int> bytes) =>
      archive.addFile(ArchiveFile.bytes(name, bytes));
  add('mimetype', utf8.encode('application/epub+zip'));
  add(
    'META-INF/container.xml',
    utf8.encode(
      '<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>',
    ),
  );
  final manifest = StringBuffer();
  final spine = StringBuffer();
  for (var i = 0; i < chapters; i++) {
    manifest.write(
      '<item id="c$i" href="Text/$i.xhtml" media-type="application/xhtml+xml"/>',
    );
    spine.write('<itemref idref="c$i"/>');
    add('OEBPS/Text/$i.xhtml', utf8.encode(xhtml(textChunk(chapterChars))));
  }
  for (var i = 0; i < images; i++) {
    manifest.write(
      '<item id="i$i" href="images/$i.png" media-type="image/png"/>',
    );
    add('OEBPS/images/$i.png', png(1600, 2400, noise(imageBytes, i)));
  }
  add(
    'OEBPS/content.opf',
    utf8.encode(
      '<?xml version="1.0"?><package><metadata><dc:title>量測</dc:title></metadata>'
      '<manifest>$manifest</manifest><spine>$spine</spine></package>',
    ),
  );
  return archive;
}

Archive cbz({required int pages, required int pageBytes}) {
  final archive = Archive();
  for (var i = 0; i < pages; i++) {
    archive.addFile(
      ArchiveFile.bytes(
        '${(i + 1).toString().padLeft(3, '0')}.png',
        png(1600, 2400, noise(pageBytes, i)),
      ),
    );
  }
  return archive;
}

Archive backup({
  required int chapters,
  required int chapterChars,
  required int sources,
  required int books,
}) {
  final archive = Archive();
  void add(String name, Object json) =>
      archive.addFile(ArchiveFile.string(name, jsonEncode(json)));
  add('manifest.json', {'schemaVersion': 30, 'syncDeviceId': 'phone'});
  add('bookSources.json', [
    for (var i = 0; i < sources; i++)
      {
        'bookSourceUrl': 'https://s$i.example',
        'bookSourceName': '來源 $i',
        'ruleSearch': {'bookList': '.list li'},
      },
  ]);
  add('bookshelf.json', [
    for (var i = 0; i < books; i++)
      {
        'bookUrl': 'https://s$i.example/b',
        'name': '書 $i',
        'author': '作者 $i',
        'origin': 'https://s$i.example',
        'isInBookshelf': true,
      },
  ]);
  add('readerChapterContents.json', [
    for (var i = 0; i < chapters; i++)
      {
        'contentKey': 'k$i',
        'origin': 'https://s.example',
        'bookUrl': 'https://s.example/b',
        'chapterUrl': 'c$i',
        'chapterIndex': i,
        'status': 1,
        'content': textChunk(chapterChars),
        'updatedAt': 1,
      },
  ]);
  return archive;
}

void main() {
  report(
    'EPUB 300 章 × 30 KB + 20 張 2 MB 圖',
    epub(chapters: 300, chapterChars: 30000, images: 20, imageBytes: 2 << 20),
  );
  report(
    'EPUB 1000 章 × 30 KB + 100 張 3 MB 圖',
    epub(chapters: 1000, chapterChars: 30000, images: 100, imageBytes: 3 << 20),
  );
  report('CBZ 200 張 1 MB', cbz(pages: 200, pageBytes: 1 << 20));
  report(
    '備份 3000 章 × 8 KB 正文 + 500 書源 + 500 本書',
    backup(chapters: 3000, chapterChars: 8000, sources: 500, books: 500),
  );
  // 高壓縮率的小檔：50 KB 重複 XML 與 1 KB 全白 PNG。
  final repeat = Archive()
    ..addFile(ArchiveFile.string('a.xhtml', xhtml(textChunk(50000))));
  report('單一章節 50 KB 重複字', repeat);
  final white = Archive()
    ..addFile(ArchiveFile.bytes('white.png', png(1000, 1000, noise(1024, 0))));
  report('1 KB 全白圖', white);
}
