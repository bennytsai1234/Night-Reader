import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/comic/comic_chapter_files.dart';
import 'package:night_reader/core/storage/bounded_zip_archive.dart';
import 'package:path/path.dart' as p;

import '../../features/comic_reader/comic_test_pages.dart';
import '../../support/archive_fixtures.dart';

/// 只有 PNG 檔頭（簽章加 IHDR）的圖，讀得出寬高就夠了。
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

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('comic-files-'));
  tearDown(() => temp.deleteSync(recursive: true));

  String writeCbz(
    Map<String, List<int>> files, {
    String name = 'chapter.cbz',
    bool stored = false,
    Uint8List Function(Uint8List bytes)? patch,
  }) {
    final archive = Archive();
    files.forEach((name, bytes) {
      final file = ArchiveFile.bytes(name, bytes);
      if (stored) file.compression = CompressionType.none;
      archive.add(file);
    });
    final path = p.join(temp.path, name);
    final encoded = Uint8List.fromList(ZipEncoder().encode(archive));
    File(path).writeAsBytesSync(patch == null ? encoded : patch(encoded));
    return path;
  }

  test('自然排序：數字照數值、不分大小寫', () {
    final names = ['10.jpg', '2.jpg', 'P1.jpg', 'p01b.jpg', '1.jpg', '002.png']
      ..sort(ComicChapterFiles.compareNatural);
    // 數值相同時照後面的字比：`2.jpg` 在 `002.png` 前面。
    expect(names, [
      '1.jpg',
      '2.jpg',
      '002.png',
      '10.jpg',
      'P1.jpg',
      'p01b.jpg',
    ]);
  });

  test('圖片資料夾：只收圖片、照名稱排、讀得出寬高', () async {
    final dir = Directory(p.join(temp.path, 'ch'))..createSync();
    File(p.join(dir.path, '10.png')).writeAsBytesSync(png(800, 1200));
    File(p.join(dir.path, '2.png')).writeAsBytesSync(png(800, 600));
    File(p.join(dir.path, 'noext')).writeAsBytesSync(png(400, 400));
    File(p.join(dir.path, 'notes.txt')).writeAsStringSync('x');
    File(p.join(dir.path, '.hidden.png')).writeAsBytesSync(png(1, 1));

    final chapter = await ComicChapterFiles.open(dir.path);
    final pages = chapter.pages;
    expect(pages, const [
      ComicPage(name: '2.png', width: 800, height: 600),
      ComicPage(name: '10.png', width: 800, height: 1200),
      ComicPage(name: 'noext', width: 400, height: 400),
    ]);
    expect(pages.first.aspectRatio, 0.75);
    expect(await chapter.read('10.png'), png(800, 1200));
    expect(await chapter.read('gone.png'), isNull);
  });

  test('同一張超限圖片從資料夾和 CBZ 讀取都會擋下', () {
    final image = stripedPng(8, 8, 1, 1);
    const limits = ArchiveLimit(maxTotalBytes: 1024, maxEntryBytes: 16);
    final dir = Directory(p.join(temp.path, '第1話'))..createSync();
    File(p.join(dir.path, '1.png')).writeAsBytesSync(image);
    final cbz = writeCbz({'1.png': image});

    for (final path in [cbz, dir.path]) {
      expect(
        () => ComicChapterFiles.readPageSync(path, '1.png', limits: limits),
        throwsA(
          isA<ArchiveLimitException>().having(
            (error) => error.message,
            'message',
            allOf(contains('1.png'), contains('16'), contains('上限')),
          ),
        ),
        reason: path,
      );
    }
  });

  test('資料夾列圖和開話都先檢查單張、合計與張數，剛好到上限可讀', () async {
    final dir = Directory(p.join(temp.path, '第2話'))..createSync();
    final image = png(10, 20);
    File(p.join(dir.path, '1.png')).writeAsBytesSync(image);
    File(p.join(dir.path, '2')).writeAsBytesSync(image);
    File(p.join(dir.path, '.3.png')).writeAsBytesSync(image);
    File(p.join(dir.path, '4.txt')).writeAsBytesSync(image);

    for (final limits in const [
      ArchiveLimit(maxTotalBytes: 66, maxEntryBytes: 32),
      ArchiveLimit(maxTotalBytes: 65, maxEntryBytes: 33),
      ArchiveLimit(maxTotalBytes: 66, maxEntryBytes: 33, maxEntries: 1),
    ]) {
      final refused = throwsA(
        isA<ArchiveLimitException>().having(
          (e) => e.message,
          'message',
          allOf(contains('第2話'), contains('上限')),
        ),
      );
      expect(
        () => ComicChapterFiles.listPagesSync(dir.path, limits: limits),
        refused,
      );
      await expectLater(
        ComicChapterFiles.open(dir.path, limits: limits),
        refused,
      );
    }
    const exact = ArchiveLimit(
      maxTotalBytes: 66,
      maxEntryBytes: 33,
      maxEntries: 2,
    );
    final chapter = await ComicChapterFiles.open(dir.path, limits: exact);
    expect(chapter.pages.map((p) => p.name), ['1.png', '2']);
    expect(await chapter.read('2'), image);
  });

  test('資料夾開話後換成超限圖片，只擋那張，換回來可以再讀', () async {
    const limits = ArchiveLimit(maxTotalBytes: 1024, maxEntryBytes: 33);
    final original = png(10, 20);
    final file = File(p.join(temp.path, '1.png'))..writeAsBytesSync(original);
    File(p.join(temp.path, '2.png')).writeAsBytesSync(original);
    final chapter = await ComicChapterFiles.open(temp.path, limits: limits);
    file.writeAsBytesSync([...original, 0]);
    await expectLater(
      chapter.read('1.png'),
      throwsA(isA<ArchiveLimitException>()),
    );
    expect(await chapter.read('2.png'), original);
    file.writeAsBytesSync(original);
    expect(await chapter.read('1.png'), original);
  });

  test('開話後一張變大、單張還合格但整話已超限，不把它讀進來', () async {
    const limits = ArchiveLimit(maxTotalBytes: 67, maxEntryBytes: 40);
    final data = png(10, 20);
    final first = File(p.join(temp.path, '1.png'))..writeAsBytesSync(data);
    final second = File(p.join(temp.path, '2.png'))..writeAsBytesSync(data);
    final chapter = await ComicChapterFiles.open(temp.path, limits: limits);
    first.writeAsBytesSync([...data, 1]);
    expect(await chapter.read('1.png'), [...data, 1]);
    second.writeAsBytesSync([...data, 2]);
    await expectLater(
      chapter.read('2.png'),
      throwsA(isA<ArchiveLimitException>()),
    );
    first.writeAsBytesSync(data);
    expect(await chapter.read('1.png'), data);
    expect(await chapter.read('2.png'), [...data, 2]);
  });

  test('資料夾分張讀取共用一話的總量，重讀同一張不重複計算', () {
    const limits = ArchiveLimit(maxTotalBytes: 65, maxEntryBytes: 33);
    final budget = ArchiveReadBudget(limits);
    final data = png(10, 20);
    for (final name in ['1.png', '2.png']) {
      File(p.join(temp.path, name)).writeAsBytesSync(data);
    }
    Uint8List? read(String name) => ComicChapterFiles.readPageSync(
      temp.path,
      name,
      limits: limits,
      budget: budget,
    );

    expect(read('1.png'), data);
    expect(read('1.png'), data);
    expect(budget.bytes, data.length);
    expect(() => read('2.png'), throwsA(isA<ArchiveLimitException>()));
    expect(budget.bytes, data.length);
    expect(read('gone.png'), isNull);
  });

  test('CBZ：資料夾裡的圖一起排，跳過隱藏檔與非圖片，讀檔頭的寬高', () async {
    final path = writeCbz({
      'vol/b/1.png': png(100, 300),
      'vol/a/2.png': png(100, 200),
      'vol/a/10.png': png(100, 100),
      '__MACOSX/vol/a/._2.png': [0, 1, 2],
      'info.txt': 'hello'.codeUnits,
    });

    final chapter = await ComicChapterFiles.open(path);
    final pages = chapter.pages;
    expect(pages.map((page) => page.name), [
      'vol/a/2.png',
      'vol/a/10.png',
      'vol/b/1.png',
    ]);
    expect(pages.map((page) => page.height), [200, 100, 300]);
    expect(await chapter.read('vol/b/1.png'), png(100, 300));
    expect(await chapter.read('missing.png'), isNull);
  });

  Uint8List noise(int length, int seed) => Uint8List.fromList([
    for (var i = 0; i < length; i++) (i * 31 + seed * 7 + (i >> 3)) & 0xFF,
  ]);

  for (final stored in [true, false]) {
    test('CBZ ${stored ? '原樣存著' : 'Deflate 壓縮'}的圖：直接讀那一段，'
        '和整個解析讀到的一樣', () async {
      final files = <String, List<int>>{
        '01.png': [...png(10, 20), ...noise(5000, 1)],
        '第 2 話/02 夜.png': [...png(10, 30), ...noise(70000, 2)],
        'deep/a/b/03.png': [...png(10, 40), ...noise(10, 3)],
      };
      final path = writeCbz(files, stored: stored);
      final chapter = await ComicChapterFiles.open(path);
      for (final page in chapter.pages) {
        final bytes = await chapter.read(page.name);
        expect(bytes, files[page.name], reason: page.name);
        expect(bytes, ComicChapterFiles.readPageSync(path, page.name));
      }
    });
  }

  test('CBZ 打開後檔案換了：照新的檔讀，不用舊的位置', () async {
    final path = writeCbz({
      '1.png': [...png(10, 20), ...noise(300, 1)],
      '2.png': [...png(10, 20), ...noise(300, 2)],
    }, stored: true);
    final chapter = await ComicChapterFiles.open(path);
    final replacement = [...png(10, 20), ...noise(900, 9)];
    // 換成內容不同、長度也不同的檔（重抓這一話後重新打包）。
    writeCbz({'cover.png': png(1, 1), '2.png': replacement}, stored: true);
    expect(await chapter.read('2.png'), replacement);
    File(path).deleteSync();
    expect(await chapter.read('2.png'), isNull);
  });

  test('CBZ 的 ComicInfo.xml 記齊寬高時直接用，沒記齊時讀檔頭', () async {
    const info = '''<?xml version="1.0" encoding="utf-8"?>
<ComicInfo><Pages>
  <Page Image="0" ImageWidth="11" ImageHeight="22" />
  <Page Image="1" ImageWidth="33" ImageHeight="44" />
</Pages></ComicInfo>''';
    final recorded = writeCbz({
      '1.png': png(100, 100),
      '2.png': png(100, 100),
      'ComicInfo.xml': info.codeUnits,
    });
    expect(
      (await ComicChapterFiles.open(recorded)).pages.map((p) => p.height),
      [22, 44],
    );

    File(recorded).deleteSync();
    final partial = writeCbz({
      '1.png': png(100, 100),
      '2.png': png(100, 150),
      '3.png': png(100, 200),
      'ComicInfo.xml': info.codeUnits,
    });
    expect((await ComicChapterFiles.open(partial)).pages.map((p) => p.height), [
      100,
      150,
      200,
    ]);
  });

  test('解開後超過總量：這一話打不開並說出原因', () async {
    final path = writeCbz(
      {
        for (var i = 0; i < 10; i += 1)
          '${i.toString().padLeft(2, '0')}.png': noise(1024, i),
      },
      patch: (bytes) {
        var patched = bytes;
        for (var i = 0; i < 10; i += 1) {
          patched = patchZipEntry(
            patched,
            '${i.toString().padLeft(2, '0')}.png',
            uncompressedSize: 1,
          );
        }
        return patched;
      },
    );
    await expectLater(
      ComicChapterFiles.open(
        path,
        limits: const ArchiveLimit(
          maxTotalBytes: 3 * 1024,
          maxEntryBytes: 2 * 1024,
        ),
      ),
      throwsA(
        isA<ArchiveLimitException>().having(
          (error) => error.message,
          'message',
          allOf(contains('解開後超過'), contains('上限')),
        ),
      ),
    );
  });

  test('單一張圖的表頭謊報大小：只有那張讀不出來，其他照常', () async {
    const info = '''<?xml version="1.0" encoding="utf-8"?>
<ComicInfo><Pages>
  <Page Image="0" ImageWidth="11" ImageHeight="22" />
  <Page Image="1" ImageWidth="33" ImageHeight="44" />
</Pages></ComicInfo>''';
    final normal = [...png(10, 20), ...noise(100, 1)];
    // 重複的 0 壓縮後只有幾十位元組，單檔上限擋不到壓縮後大小，要等實際
    // 解開 64 KiB 才擋（表頭另外謊報成 10）。
    final page = [...png(10, 30), ...List.filled(64 * 1024, 0)];
    final path = writeCbz({
      '1.png': normal,
      '2.png': page,
      'ComicInfo.xml': info.codeUnits,
    }, patch: (bytes) => patchZipEntry(bytes, '2.png', uncompressedSize: 10));
    final chapter = await ComicChapterFiles.open(
      path,
      limits: const ArchiveLimit(maxTotalBytes: 1 << 20, maxEntryBytes: 1024),
    );

    expect(await chapter.read('1.png'), normal);
    await expectLater(
      chapter.read('2.png'),
      throwsA(
        isA<ArchiveLimitException>().having(
          (error) => error.message,
          'message',
          allOf(contains('2.png'), contains('上限')),
        ),
      ),
    );
  });

  test('原樣存著的圖整段比上限大：那張讀不出來', () async {
    const info = '''<?xml version="1.0" encoding="utf-8"?>
<ComicInfo><Pages>
  <Page Image="0" ImageWidth="11" ImageHeight="22" />
</Pages></ComicInfo>''';
    final page = [...png(10, 30), ...noise(2048, 4)];
    final path = writeCbz(
      {'1.png': page, 'ComicInfo.xml': info.codeUnits},
      stored: true,
      patch: (bytes) => patchZipEntry(bytes, '1.png', uncompressedSize: 10),
    );
    final chapter = await ComicChapterFiles.open(
      path,
      limits: const ArchiveLimit(maxTotalBytes: 1 << 20, maxEntryBytes: 1024),
    );

    await expectLater(
      chapter.read('1.png'),
      throwsA(
        isA<ArchiveLimitException>().having(
          (error) => error.message,
          'message',
          allOf(contains('1.png'), contains('上限')),
        ),
      ),
    );
  });

  test('symlink 項目跳過：不列進頁面，也不跟著解開', () async {
    final path = writeCbz(
      {'1.png': png(10, 20), '2.png': noise(2048, 1)},
      patch: (bytes) => patchZipEntry(
        bytes,
        '2.png',
        symlink: true,
        uncompressedSize: 100 * 1024 * 1024,
      ),
    );
    final chapter = await ComicChapterFiles.open(
      path,
      limits: const ArchiveLimit(maxTotalBytes: 1 << 20, maxEntryBytes: 1024),
    );

    expect(chapter.pages.map((page) => page.name), ['1.png']);
    expect(await chapter.read('2.png'), isNull);
  });

  test('實測最大值 200 張 1 MiB 的 CBZ 照常列出與讀圖', () async {
    final page = [...png(100, 200), ...noise(1 << 20, 5)];
    final path = writeCbz({
      for (var i = 0; i < 200; i += 1)
        '${i.toString().padLeft(3, '0')}.png': page,
    }, stored: true);
    final chapter = await ComicChapterFiles.open(path);

    expect(chapter.pages, hasLength(200));
    expect(await chapter.read('000.png'), page);
    expect(await chapter.read('199.png'), page);
  });

  test('章節不存在時丟出錯誤，不是 ZIP 的檔沒有圖', () async {
    await expectLater(
      ComicChapterFiles.open(p.join(temp.path, 'none')),
      throwsA(isA<FileSystemException>()),
    );
    final bad = File(p.join(temp.path, 'bad.cbz'))..writeAsStringSync('nope');
    expect((await ComicChapterFiles.open(bad.path)).pages, isEmpty);
  });
}
