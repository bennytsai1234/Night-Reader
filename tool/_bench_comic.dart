// 一次性量測：打開一話 CBZ、逐張讀圖的耗時。用完刪掉。
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:night_reader/core/comic/comic_chapter_files.dart';
import 'package:path/path.dart' as p;

Uint8List png(int width, int height) {
  final bytes = ByteData(33);
  const signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  for (var i = 0; i < signature.length; i++) {
    bytes.setUint8(i, signature[i]);
  }
  bytes.setUint32(8, 13);
  for (final (i, c) in 'IHDR'.codeUnits.indexed) {
    bytes.setUint8(12 + i, c);
  }
  bytes.setUint32(16, width);
  bytes.setUint32(20, height);
  return bytes.buffer.asUint8List();
}

Uint8List noise(int length, int seed) => Uint8List.fromList([
  for (var i = 0; i < length; i++) (i * 31 + seed * 7 + (i >> 3)) & 0xFF,
]);

String writeCbz(Directory dir, Map<String, List<int>> files) {
  final archive = Archive();
  files.forEach((name, bytes) {
    archive.addFile(ArchiveFile.bytes(name, bytes));
  });
  final path = p.join(dir.path, 'chapter.cbz');
  File(path).writeAsBytesSync(ZipEncoder().encode(archive));
  return path;
}

String comicInfo(int count) {
  final pages = [
    for (var i = 0; i < count; i++)
      '<Page Image="$i" ImageWidth="800" ImageHeight="1200" />',
  ].join();
  return '<?xml version="1.0" encoding="utf-8"?>'
      '<ComicInfo><Pages>$pages</Pages></ComicInfo>';
}

Future<void> main() async {
  final dir = Directory.systemTemp.createTempSync('bench-comic-');
  const count = 40;
  final files = <String, List<int>>{
    for (var i = 0; i < count; i++)
      '${(i + 1).toString().padLeft(3, '0')}.png': [
        ...png(800, 1200),
        ...noise(800 * 1024, i),
      ],
  };
  final withoutInfo = writeCbz(dir, files);
  final withInfo = writeCbz(dir, {
    ...files,
    'ComicInfo.xml': comicInfo(count).codeUnits,
  });
  for (var round = 0; round < 3; round++) {
    for (final (label, path) in [
      ('no-info', withoutInfo),
      ('with-info', withInfo),
    ]) {
      final watch = Stopwatch()..start();
      final chapter = await ComicChapterFiles.open(path);
      final opened = watch.elapsedMicroseconds;
      var bytes = 0;
      for (final page in chapter.pages) {
        bytes += (await chapter.read(page.name))!.length;
      }
      watch.stop();
      stdout.writeln(
        '$label round $round: open ${opened / 1000}ms, '
        'pages ${(watch.elapsedMicroseconds - opened) / 1000}ms, '
        '$bytes bytes',
      );
    }
  }
  dir.deleteSync(recursive: true);
}
