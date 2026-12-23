import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/local_book/txt_parser.dart';
import 'package:night_reader/core/utils/encoding_detect.dart';

import '../../support/heavy.dart';
import '../../support/txt_split_reference.dart';

/// 每份內容預設試的塊大小。
final _chunks = heavyTests
    ? const [16, 17, 31, 64, 97, 256, 1000, 4096]
    : const [31, 97, 1000];

/// 一塊一塊讀的分章（[TxtParser.splitChapters]）和整份讀進來的切法
/// （[TxtSplitReference]）比：章名、位元組範圍、分卷、簡介與編碼都要一樣。
/// 塊設成幾十到幾百位元組，逼出章名、字、換行與 BOM 落在塊邊界的情況。
void main() {
  late Directory dir;
  var serial = 0;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('txt_chunks_');
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });

  Future<void> same(
    Uint8List bytes, {
    String? charset,
    RegExp? pattern,
    List<int>? chunks,
    String? reason,
  }) async {
    final file = File('${dir.path}/${serial++}.txt');
    await file.writeAsBytes(bytes);
    final expected = TxtSplitReference.splitBytes(
      bytes,
      customPattern: pattern,
      charset: charset,
    );
    for (final size in [
      ...?chunks,
      if (chunks == null) ..._chunks,
      TxtParser.defaultChunkBytes,
    ]) {
      final actual = await TxtParser(
        file,
        chunkBytes: size,
      ).splitChapters(customPattern: pattern, charset: charset);
      expect(actual.charset, expected.charset, reason: '$reason 塊 $size');
      expect(actual.intro, expected.intro, reason: '$reason 塊 $size');
      expect(actual.chapters, expected.chapters, reason: '$reason 塊 $size');
    }
  }

  Uint8List encode(String text, String charset, {bool bom = false}) {
    final body = EncodingDetect.encodeWithCharset(text, charset);
    if (!bom) return body;
    final mark = switch (charset) {
      'UTF-8' => const [0xEF, 0xBB, 0xBF],
      'UTF-16LE' => const [0xFF, 0xFE],
      'UTF-16BE' => const [0xFE, 0xFF],
      _ => const <int>[],
    };
    return Uint8List.fromList([...mark, ...body]);
  }

  const encodings = [
    ('UTF-8', false),
    ('UTF-8', true),
    ('GBK', false),
    ('GB18030', false),
    ('Big5', false),
    ('UTF-16LE', true),
    ('UTF-16BE', true),
    ('UTF-16LE', false),
  ];

  String body(String marker, [int repeat = 300]) =>
      '　　$marker${'他說：「走吧。」她點頭。' * repeat}\n';

  final titled = [
    '书名：測試\n作者：某人\n\n',
    for (var i = 1; i <= 12; i++) '第$i章 標題$i\n${body('$i', 40 + i * 7)}',
    '第十三卷 分卷\n\n',
    '第十四章 卷後\n${body('卷', 50)}',
    '番外\n${body('番', 30)}',
  ].join();

  group('各種編碼都和整份切的一樣', () {
    for (final (charset, bom) in encodings) {
      test('$charset${bom ? '（有 BOM）' : ''}：有章名、前言與分卷', () async {
        await same(encode(titled, charset, bom: bom), reason: charset);
        await same(
          encode(titled, charset, bom: bom),
          charset: charset,
          reason: '指定 $charset',
        );
      });

      test('$charset${bom ? '（有 BOM）' : ''}：沒有章名照字數切', () async {
        final text = List.generate(
          900,
          (i) => '第$i行沒有章名的一段文字，夾著英文 abc 與 emoji 😀。\n',
        ).join();
        await same(encode(text, charset, bom: bom), reason: charset);
      });
    }

    test('只寫 UTF-16 時照開頭的 BOM 決定大端或小端', () async {
      await same(encode(titled, 'UTF-16LE', bom: true), charset: 'UTF-16');
      await same(encode(titled, 'UTF-16BE', bom: true), charset: 'UTF-16');
      await same(encode(titled, 'UTF-16BE'), charset: 'UTF-16');
    });

    test('指定錯的編碼也一樣', () async {
      final utf8Bytes = encode(titled, 'UTF-8', bom: true);
      for (final wrong in ['GBK', 'Big5', 'GB18030', 'UTF-16LE', 'UTF-16BE']) {
        await same(utf8Bytes, charset: wrong, reason: wrong, chunks: [17, 97]);
      }
      await same(encode(titled, 'GBK'), charset: 'UTF-8', chunks: [17, 97]);
    });

    test('解碼器不認得的編碼名字（照 UTF-8 解、照編回去的長度算位置）', () async {
      await same(
        encode(titled, 'UTF-8', bom: true),
        charset: 'windows-1252',
        chunks: [17, 97],
      );
    });
  });

  group('邊界', () {
    test('空檔與只有 BOM 的檔分不出章', () async {
      await same(Uint8List(0));
      await same(Uint8List.fromList([0xEF, 0xBB, 0xBF]));
      await same(Uint8List.fromList([0xFF, 0xFE]));
      await same(Uint8List.fromList([0xFE, 0xFF]), charset: 'UTF-16BE');
      final result = await TxtParser(
        File('${dir.path}/empty.txt')..writeAsBytesSync(const []),
      ).splitChapters();
      expect(result.chapters, isEmpty);
      expect(result.intro, isNull);
    });

    test('只有空白的檔也分不出章', () async {
      final blank = '\n\n　　\r\n \t\n' * 3000;
      for (final (charset, bom) in encodings) {
        await same(encode(blank, charset, bom: bom), reason: charset);
        final file = File('${dir.path}/${serial++}.txt')
          ..writeAsBytesSync(encode(blank, charset, bom: bom));
        final result = await TxtParser(file).splitChapters(charset: charset);
        expect(result.chapters, isEmpty, reason: charset);
      }
    });

    test('檔案中間的 U+FEFF 是正文裡的字', () async {
      final text = titled.replaceAll('\n第', '\n﻿第').replaceFirst('他說', '﻿他說');
      for (final (charset, bom) in encodings) {
        await same(encode(text, charset, bom: bom), reason: charset);
      }
      // 開頭兩個 BOM：只跳過第一個。
      await same(
        Uint8List.fromList([
          0xEF,
          0xBB,
          0xBF,
          ...encode(titled, 'UTF-8', bom: true),
        ]),
      );
    });

    test('超長的一章、整段沒有換行，切點落在 emoji 中間時往後一個字', () async {
      const title = '第一章 很長\n';
      final prefix = 'a' * (TxtParser.maxChapterChars - 1);
      final text =
          '$title$prefix😀${'b' * 60000}${'字' * 30000}\n第二章 結束\n${body('尾')}';
      for (final (charset, bom) in encodings) {
        await same(
          encode(text, charset, bom: bom),
          reason: charset,
          chunks: heavyTests ? const [17, 97, 4096] : const [97],
        );
      }
    });

    test('沒有章名、整份沒有換行', () async {
      final text = List.generate(40000, (i) => i.isEven ? '字' : '😀').join();
      for (final (charset, bom) in encodings) {
        await same(
          encode(text, charset, bom: bom),
          reason: charset,
          chunks: heavyTests ? const [17, 97, 4096] : const [97],
        );
      }
    });

    test('換行是 CRLF', () async {
      final text = titled.replaceAll('\n', '\r\n');
      for (final (charset, bom) in encodings) {
        await same(encode(text, charset, bom: bom), reason: charset);
      }
    });

    test('第一個章名前、章名後各有超過一章長度的空白', () async {
      final blank = ' \n　\t' * 20000;
      final text = '$blank第一章 開始\n$blank第二章 有字\n${body('乙')}第三章 末\n$blank';
      await same(encode(text, 'UTF-8'), chunks: [97, 4096]);
      await same(encode(text, 'UTF-16LE', bom: true), chunks: [97, 4096]);
    });

    test('前言超過 500 字當簡介，前言很長也切', () async {
      final lead = '前面的話，' * 20000;
      final text = '$lead\n${titled.substring(titled.indexOf('第1章'))}';
      await same(encode(text, 'UTF-8'), chunks: [97, 4096]);
      await same(encode(text, 'GBK'), chunks: [97, 4096]);
      final short =
          '  簡介一段。  \n\n  \n${titled.substring(titled.indexOf('第1章'))}';
      await same(encode(short, 'UTF-8'));
    });

    test('章名跨行（規則的 \\s 吃得到換行）', () async {
      final pattern = RegExp(r'第\s{0,4}\d+\s{0,4}章.{0,10}$', multiLine: true);
      final text = [
        '開頭\n',
        for (var i = 1; i <= 8; i++) '第\n$i\n章 跨行$i\n${body('$i', 30)}',
      ].join();
      await same(encode(text, 'UTF-8'), pattern: pattern);
      await same(encode(text, 'UTF-16BE'), pattern: pattern);
    });

    test('GBK 後面有一個壞掉的位元組時整份改照編回去的長度算位置', () async {
      final good = encode(titled, 'GBK');
      final broken = Uint8List.fromList([
        ...good.sublist(0, good.length - 200),
        0x81,
        0x0A,
        ...good.sublist(good.length - 200),
        0x81,
      ]);
      await same(broken, charset: 'GBK');
      await same(broken);
      final big5 = encode(titled, 'Big5');
      await same(
        Uint8List.fromList([
          ...big5.sublist(0, 900),
          0xA4,
          0x0A,
          ...big5.sublist(900),
        ]),
        charset: 'Big5',
      );
    });
  });

  // 用很小的塊讀幾萬次檔，Windows 上會超過預設的 30 秒。
  test('隨機內容、隨機塊大小都和整份切的一樣', () async {
    final random = Random(testSeed);
    const pieces = [
      '字',
      '他說',
      '。',
      '「',
      '」',
      '　',
      ' ',
      '\t',
      '\n',
      '\n',
      '\r\n',
      'abc',
      '123',
      '😀',
      '﻿',
      '第',
      '章',
      '節',
      '卷',
      '番外',
    ];
    String title() => switch (random.nextInt(6)) {
      0 => '第${random.nextInt(3000)}章 ${'題' * random.nextInt(8)}',
      1 => '第${['一', '十二', '三百', '兩千'][random.nextInt(4)]}章',
      2 => '序章',
      3 => 'Chapter ${random.nextInt(99)} Go',
      4 => '第${random.nextInt(9)}卷',
      _ => '第\n${random.nextInt(9)}章 跨行',
    };
    for (var round = 0; round < (heavyTests ? 60 : 4); round++) {
      final buffer = StringBuffer();
      final target = 20000 + random.nextInt(160000);
      while (buffer.length < target) {
        if (random.nextInt(400) == 0) {
          buffer.write('\n${title()}\n');
        } else if (random.nextInt(3000) == 0) {
          buffer.write(' ' * random.nextInt(70000));
        } else {
          buffer.write(pieces[random.nextInt(pieces.length)]);
        }
      }
      final (charset, bom) = encodings[random.nextInt(encodings.length)];
      var bytes = encode(buffer.toString(), charset, bom: bom);
      if (random.nextBool()) {
        // 偶爾插幾個壞掉的位元組。
        final noisy = bytes.toList();
        for (var i = 0; i < 3; i++) {
          noisy.insert(
            random.nextInt(noisy.length),
            [0x81, 0xFF, 0xE4, 0xA4, 0x0A][random.nextInt(5)],
          );
        }
        bytes = Uint8List.fromList(noisy);
      }
      await same(
        bytes,
        charset: random.nextBool() ? charset : null,
        chunks: [16 + random.nextInt(300), 300 + random.nextInt(5000)],
        reason: '種子 $testSeed round $round $charset',
      );
    }
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('一章的字數一塊一塊算，和整段解碼的長度一樣', () async {
    for (final (charset, bom) in encodings) {
      final bytes = encode(titled, charset, bom: bom);
      final file = File('${dir.path}/${serial++}.txt')..writeAsBytesSync(bytes);
      final split = await TxtParser(file).splitChapters(charset: charset);
      final handle = file.openSync();
      addTearDown(handle.closeSync);
      final ranges = [
        for (final chapter in split.chapters)
          (chapter['start'] as int, chapter['end'] as int),
        (0, bytes.length),
        (1, bytes.length - 1),
      ];
      for (final (start, end) in ranges) {
        for (final size in [16, 33, 4096]) {
          expect(
            TxtParser.decodedLength(
              handle,
              start,
              end,
              charset,
              chunkBytes: size,
            ),
            EncodingDetect.decodeWithCharset(
              bytes.sublist(start, end),
              charset,
            ).length,
            reason: '$charset $start-$end 塊 $size',
          );
        }
      }
    }
  });

  test('超過上限的檔不讀、丟出原因', () async {
    final file = File('${dir.path}/big.txt')
      ..writeAsBytesSync(utf8.encode(titled));
    await expectLater(
      TxtParser(file, maxBytes: 100).splitChapters(),
      throwsA(
        isA<Exception>().having(
          (error) => '$error',
          'message',
          contains('檔案太大'),
        ),
      ),
    );
  });
}
