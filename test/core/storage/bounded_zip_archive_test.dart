import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/storage/bounded_zip_archive.dart';
import 'package:path/path.dart' as p;

import '../../support/archive_fixtures.dart';
import '../../support/heavy.dart';

Uint8List noise(int length, int seed) => Uint8List.fromList([
  for (var i = 0; i < length; i += 1) (i * 31 + seed * 7 + (i >> 3)) & 0xff,
]);

Uint8List encodeZip(Map<String, List<int>> files, {bool stored = false}) {
  final archive = Archive();
  files.forEach((name, bytes) {
    final file = ArchiveFile.bytes(name, bytes);
    if (stored) file.compression = CompressionType.none;
    archive.addFile(file);
  });
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

/// 把一般 ZIP 的結尾改成 Zip64：項目數、目錄大小與位置搬到 Zip64 結尾記錄，
/// 原本的結尾只留「看那一筆」的記號。
Uint8List _asZip64(List<int> zip) {
  final end = zip.length - 22;
  final old = ByteData.sublistView(Uint8List.fromList(zip), end);
  assert(old.getUint32(0, Endian.little) == 0x06054b50);
  final count = old.getUint16(10, Endian.little);
  final tail = ByteData(56 + 20 + 22)
    ..setUint32(0, 0x06064b50, Endian.little)
    ..setUint64(4, 44, Endian.little)
    ..setUint16(12, 45, Endian.little)
    ..setUint16(14, 45, Endian.little)
    ..setUint64(24, count, Endian.little)
    ..setUint64(32, count, Endian.little)
    ..setUint64(40, old.getUint32(12, Endian.little), Endian.little)
    ..setUint64(48, old.getUint32(16, Endian.little), Endian.little)
    ..setUint32(56, 0x07064b50, Endian.little)
    ..setUint64(64, end, Endian.little)
    ..setUint32(72, 1, Endian.little)
    ..setUint32(76, 0x06054b50, Endian.little)
    ..setUint16(84, 0xffff, Endian.little)
    ..setUint16(86, 0xffff, Endian.little)
    ..setUint32(88, 0xffffffff, Endian.little)
    ..setUint32(92, 0xffffffff, Endian.little);
  return Uint8List.fromList([
    ...zip.sublist(0, end),
    ...tail.buffer.asUint8List(),
  ]);
}

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('bounded-archive-'));
  tearDown(() => temp.deleteSync(recursive: true));

  String write(String name, Uint8List bytes) {
    final path = p.join(temp.path, name);
    File(path).writeAsBytesSync(bytes);
    return path;
  }

  test('上限是實測最大值的約十倍', () {
    expect(ArchiveLimits.comic.maxTotalBytes, greaterThanOrEqualTo(200 << 20));
    expect(ArchiveLimits.epub.maxTotalBytes, greaterThanOrEqualTo(386 << 20));
    expect(ArchiveLimits.backup.maxEntryBytes, 128 << 20);
    expect(ArchiveLimits.backup.maxExpansionRatio, greaterThanOrEqualTo(11));
  });

  test('Deflate 與原樣存著的檔案都讀得出來', () {
    final files = {'a.txt': noise(3000, 1), 'b.txt': noise(5000, 2)};
    for (final stored in [false, true]) {
      final archive = BoundedZipArchive.open(
        write('both-$stored.zip', encodeZip(files, stored: stored)),
        limits: const ArchiveLimit(
          maxTotalBytes: 1 << 20,
          maxEntryBytes: 1 << 20,
        ),
      );
      addTearDown(archive.close);

      expect(archive.files.map((entry) => entry.name), ['a.txt', 'b.txt']);
      expect(archive.read('a.txt'), files['a.txt']);
      expect(archive.read('a.txt'), files['a.txt']);
      expect(archive.read('b.txt'), files['b.txt']);
      expect(archive.read('missing'), isNull);
    }
  });

  test('bzip2 壓縮的項目也讀得出來', () {
    final content = noise(2000, 6);
    final source = Archive();
    source.addFile(
      ArchiveFile.bytes('a.bin', content)..compression = CompressionType.bzip2,
    );
    final path = write(
      'bzip2.zip',
      Uint8List.fromList(ZipEncoder().encode(source)),
    );
    final archive = BoundedZipArchive.open(
      path,
      limits: const ArchiveLimit(
        maxTotalBytes: 1 << 20,
        maxEntryBytes: 1 << 20,
      ),
    );
    addTearDown(archive.close);

    expect(archive.read('a.bin'), content);
  });

  test('data descriptor：本地表頭大小是 0、大小在資料後也讀得出來', () {
    final content = noise(3000, 7);
    final path = write(
      'descriptor.zip',
      withZipDataDescriptor(encodeZip({'a.bin': content}), 'a.bin'),
    );
    final archive = BoundedZipArchive.open(
      path,
      limits: const ArchiveLimit(
        maxTotalBytes: 1 << 20,
        maxEntryBytes: 1 << 20,
      ),
    );
    addTearDown(archive.close);

    expect(archive.read('a.bin'), content);
  });

  test('本地表頭和中央目錄寫的大小不同：照中央目錄正常解開', () {
    final content = noise(3000, 8);
    final path = write(
      'local-mismatch.zip',
      patchZipLocalEntry(
        encodeZip({'a.bin': content}),
        'a.bin',
        compressedSize: 1,
        uncompressedSize: 1,
      ),
    );
    final archive = BoundedZipArchive.open(
      path,
      limits: const ArchiveLimit(
        maxTotalBytes: 1 << 20,
        maxEntryBytes: 1 << 20,
      ),
    );
    addTearDown(archive.close);

    expect(archive.read('a.bin'), content);
  });

  test('加密項目帶原因失敗，不是當掉', () {
    final path = write(
      'encrypted.zip',
      patchZipLocalEntry(
        encodeZip({'a.bin': noise(3000, 9)}),
        'a.bin',
        encrypted: true,
      ),
    );
    final archive = BoundedZipArchive.open(
      path,
      limits: const ArchiveLimit(
        maxTotalBytes: 1 << 20,
        maxEntryBytes: 1 << 20,
      ),
    );
    addTearDown(archive.close);

    expect(
      () => archive.read('a.bin'),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('加密'),
        ),
      ),
    );
  });

  test('同名項目取最後一個，重複一千次不能靠同名繞過總量', () {
    final contents = <List<int>>[
      for (var i = 0; i < 1000; i += 1) noise(1024, i),
    ];
    final path = write(
      'duplicate.zip',
      zipWithDuplicateEntries('same.bin', contents),
    );
    final archive = BoundedZipArchive.open(
      path,
      limits: const ArchiveLimit(
        maxTotalBytes: 100 * 1024,
        maxEntryBytes: 2 * 1024,
      ),
    );
    addTearDown(archive.close);

    expect(archive.files.map((entry) => entry.name), ['same.bin']);
    expect(archive.read('same.bin'), contents.last);
    expect(
      archive.checkDeclaredSize,
      throwsA(
        isA<ArchiveLimitException>().having(
          (error) => error.message,
          'message',
          contains('上限'),
        ),
      ),
    );
  });

  // 完整範圍用真的上限與十萬個項目，超過 65535 個時是 Zip64 檔。
  test('項目太多時先看結尾宣告的數量就擋，不先讀整個目錄', () {
    final count = heavyTests ? 100000 : 2000;
    final limits = heavyTests
        ? ArchiveLimits.backup
        : const ArchiveLimit(
            maxTotalBytes: 1 << 30,
            maxEntryBytes: 1 << 20,
            maxEntries: 1000,
          );
    final source = Archive();
    for (var i = 0; i < count; i += 1) {
      source.addFile(ArchiveFile.bytes('f$i', const []));
    }
    final path = write(
      'many.zip',
      Uint8List.fromList(ZipEncoder().encode(source)),
    );

    expect(
      () => BoundedZipArchive.open(path, limits: limits),
      throwsA(
        isA<ArchiveLimitException>().having(
          (error) => error.message,
          'message',
          allOf(contains('${limits.maxEntries}'), contains('上限')),
        ),
      ),
    );

    // 同一個檔放寬項目數上限後照常開；確認宣告的數量讀得對。
    final archive = BoundedZipArchive.open(
      path,
      limits: ArchiveLimit(
        maxTotalBytes: 1 << 30,
        maxEntryBytes: 1 << 20,
        maxEntries: count,
      ),
    );
    addTearDown(archive.close);
    expect(archive.files, hasLength(count));
    expect(archive.read('f${count - 1}'), isEmpty);
  });

  test('Zip64 檔的項目數寫在另一筆記錄裡：照那一筆擋，也照常開', () {
    final source = Archive();
    for (var i = 0; i < 3; i += 1) {
      source.addFile(ArchiveFile.bytes('f$i', [i]));
    }
    final path = write('zip64.zip', _asZip64(ZipEncoder().encode(source)));
    ArchiveLimit entries(int count) => ArchiveLimit(
      maxTotalBytes: 1 << 20,
      maxEntryBytes: 1 << 20,
      maxEntries: count,
    );

    expect(
      () => BoundedZipArchive.open(path, limits: entries(2)),
      throwsA(
        isA<ArchiveLimitException>().having(
          (error) => error.message,
          'message',
          contains('宣告 3 個'),
        ),
      ),
    );
    final archive = BoundedZipArchive.open(path, limits: entries(3));
    addTearDown(archive.close);
    expect(archive.files, hasLength(3));
    expect(archive.read('f2'), [2]);
  });

  test('同一個工作跨好幾次解壓縮一起算總量；同一項目不算兩次', () {
    const limit = ArchiveLimit(
      maxTotalBytes: 3 * 1024,
      maxEntryBytes: 2 * 1024,
    );
    final budget = ArchiveReadBudget(limit);
    final first = BoundedZipArchive.open(
      write('budget-a.zip', encodeZip({'a.bin': noise(1500, 1)})),
      limits: limit,
      budget: budget,
    );
    addTearDown(first.close);
    final second = BoundedZipArchive.open(
      write('budget-b.zip', encodeZip({'b.bin': noise(1500, 2)})),
      limits: limit,
      budget: budget,
    );
    addTearDown(second.close);
    final third = BoundedZipArchive.open(
      write('budget-c.zip', encodeZip({'c.bin': noise(100, 3)})),
      limits: limit,
      budget: budget,
    );
    addTearDown(third.close);

    first.read('a.bin');
    first.read('a.bin');
    expect(budget.bytes, 1500);
    expect(second.read('b.bin'), isNotNull);
    expect(budget.bytes, 3000);
    second.read('b.bin');
    expect(budget.bytes, 3000);
    expect(
      () => third.read('c.bin'),
      throwsA(
        isA<ArchiveLimitException>().having(
          (error) => error.message,
          'message',
          contains('上限'),
        ),
      ),
      reason: '加起來超過總量',
    );
  });

  test('換一個 isolate 接著算時帶著已用量與算過的項目', () {
    const limit = ArchiveLimit(
      maxTotalBytes: 3 * 1024,
      maxEntryBytes: 2 * 1024,
    );
    final path = write('resume-a.zip', encodeZip({'a.bin': noise(1500, 1)}));
    final first = ArchiveReadBudget(limit);
    final a = BoundedZipArchive.open(path, limits: limit, budget: first);
    addTearDown(a.close);
    a.read('a.bin');

    // 下一個 isolate 拿到的是帶過去的副本：解開的量與算過的項目都要接著算。
    final resumed = ArchiveReadBudget(
      limit,
      usedBytes: first.bytes,
      countedEntries: first.countedEntries,
    );
    final again = BoundedZipArchive.open(path, limits: limit, budget: resumed);
    addTearDown(again.close);
    again.read('a.bin');
    expect(resumed.bytes, 1500, reason: '同一個項目讀第二次不算');

    final b = BoundedZipArchive.open(
      write('resume-b.zip', encodeZip({'b.bin': noise(1500, 2)})),
      limits: limit,
      budget: resumed,
    );
    addTearDown(b.close);
    b.read('b.bin');
    expect(resumed.bytes, 3000);

    final c = BoundedZipArchive.open(
      write('resume-c.zip', encodeZip({'c.bin': noise(100, 3)})),
      limits: limit,
      budget: resumed,
    );
    addTearDown(c.close);
    expect(
      () => c.read('c.bin'),
      throwsA(isA<ArchiveLimitException>()),
      reason: '加上前一個 isolate 解開的，超過總量',
    );
  });

  test('解開後超過總量時失敗並說出原因', () {
    final archive = BoundedZipArchive.open(
      write(
        'total.zip',
        encodeZip({'a.bin': noise(60 * 1024, 1), 'b.bin': noise(60 * 1024, 2)}),
      ),
      limits: const ArchiveLimit(
        maxTotalBytes: 100 * 1024,
        maxEntryBytes: 100 * 1024,
      ),
    );
    addTearDown(archive.close);

    expect(
      archive.checkDeclaredSize,
      throwsA(
        isA<ArchiveLimitException>().having(
          (error) => error.message,
          'message',
          contains('上限'),
        ),
      ),
    );
  });

  test('表頭謊報解開後的大小時，照實際解開的量擋', () {
    final content = noise(64 * 1024, 3);
    final path = write(
      'lying.zip',
      patchZipEntry(
        encodeZip({'big.bin': content}),
        'big.bin',
        uncompressedSize: 10,
      ),
    );
    final archive = BoundedZipArchive.open(
      path,
      limits: const ArchiveLimit(maxTotalBytes: 1 << 20, maxEntryBytes: 1024),
    );
    addTearDown(archive.close);

    // 目錄記的 10 位元組沒有超過單檔上限，真的解開時才發現是 64 KiB。
    archive.checkDeclaredSize();
    expect(
      () => archive.read('big.bin'),
      throwsA(
        isA<ArchiveLimitException>().having(
          (error) => error.message,
          'message',
          contains('上限'),
        ),
      ),
    );
  });

  test('解開後是原檔幾百倍時失敗並說出倍數', () {
    final path = write(
      'bomb.zip',
      encodeZip({'zero.bin': Uint8List(1024 * 1024)}),
    );
    final archive = BoundedZipArchive.open(
      path,
      limits: const ArchiveLimit(
        maxTotalBytes: 4 << 20,
        maxEntryBytes: 4 << 20,
        maxExpansionRatio: 10,
      ),
    );
    addTearDown(archive.close);

    expect(
      archive.checkExpansion,
      throwsA(
        isA<ArchiveLimitException>().having(
          (error) => error.message,
          'message',
          allOf(contains('倍'), contains('上限')),
        ),
      ),
    );
  });

  test('symlink 項目跳過：不跟著解開，也不算進大小', () {
    final path = write(
      'symlink.zip',
      patchZipEntry(
        encodeZip({
          'link.png': Uint8List(32 * 1024),
          'real.png': noise(100, 4),
        }),
        'link.png',
        symlink: true,
        // 表頭謊報 100 MiB：真的把它當檔案就會被單檔上限擋下。
        uncompressedSize: 100 * 1024 * 1024,
      ),
    );
    final archive = BoundedZipArchive.open(
      path,
      limits: const ArchiveLimit(maxTotalBytes: 1 << 20, maxEntryBytes: 1024),
    );
    addTearDown(archive.close);

    expect(archive.files.map((entry) => entry.name), ['real.png']);
    expect(archive.contains('link.png'), isFalse);
    expect(archive.read('link.png'), isNull);
    expect(archive.checkDeclaredSize, returnsNormally);
  });

  test('實測最大值 200 MiB 的 CBZ 照常讀完', () {
    // 200 張 1 MiB，原樣存著（漫畫的圖本來就壓縮過）：和量到的最大 CBZ
    // 一樣大。每張的內容相同，測試不用留 200 份資料。
    final page = noise(1 << 20, 5);
    final path = write(
      'big.cbz',
      encodeZip({
        for (var i = 0; i < 200; i += 1)
          '${i.toString().padLeft(3, '0')}.png': page,
      }, stored: true),
    );
    final archive = BoundedZipArchive.open(path, limits: ArchiveLimits.comic);
    addTearDown(archive.close);

    archive
      ..checkExpansion()
      ..checkDeclaredSize();
    var total = 0;
    for (final entry in archive.files) {
      total += entry.read().length;
    }
    expect(total, 200 * (1 << 20));
  });
}
