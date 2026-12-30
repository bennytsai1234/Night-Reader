import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui show Image;
import 'dart:ui' show Rect;

import 'package:night_reader/core/utils/illustration_markers.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/features/reader/chapter/reader_content.dart';
import 'package:night_reader/features/reader/chapter/reader_content_transformer.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/illustration/illustration_images.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';

import '../../../support/picture_bytes.dart';

String _m(int index) => IllustrationMarkers.placeholder(index);

ReaderIllustrationSlot _slot(String src) =>
    (src: src, path: '/images/$src', pixelWidth: 300, pixelHeight: 200);

void main() {
  group('插圖標記', () {
    test('標記換成記號，網址依序留下', () {
      final extracted = IllustrationMarkers.extract(
        '前文<img src="https://a.test/1.jpg">後文\n'
        '<img src="https://a.test/2.png,{\'headers\':{}}">',
      );
      expect(extracted.text, '前文${_m(0)}後文\n${_m(1)}');
      expect(extracted.sources, [
        'https://a.test/1.jpg',
        "https://a.test/2.png,{'headers':{}}",
      ]);
    });

    test('拿掉標記只留字', () {
      expect(IllustrationMarkers.strip('一<img src="x.jpg">二'), '一二');
      expect(IllustrationMarkers.strip('沒有圖'), '沒有圖');
    });

    test('同一個網址同一個檔名', () {
      expect(
        BookIllustrationStorage.fileNameFor('https://a.test/1.jpg'),
        BookIllustrationStorage.fileNameFor('https://a.test/1.jpg'),
      );
      expect(
        BookIllustrationStorage.fileNameFor('https://a.test/1.jpg'),
        isNot(BookIllustrationStorage.fileNameFor('https://a.test/2.jpg')),
      );
    });
  });

  group('圖檔寬高', () {
    test('PNG', () {
      final bytes = Uint8List(24)
        ..setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        ..setAll(16, [0, 0, 0x04, 0xB0, 0, 0, 0x06, 0x40]);
      expect(ImageSize.ofBytes(bytes), (width: 1200, height: 1600));
    });

    test('JPEG 跳過前面的區段找到尺寸', () {
      final bytes = Uint8List.fromList([
        0xFF, 0xD8, // SOI
        0xFF, 0xE0, 0x00, 0x04, 0x00, 0x00, // APP0，長度 4
        0xFF, 0xC0, 0x00, 0x11, 0x08, // SOF0，精度 8
        0x02, 0x58, // 高 600
        0x03, 0x20, // 寬 800
        0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
      ]);
      expect(ImageSize.ofBytes(bytes), (width: 800, height: 600));
    });

    test('GIF', () {
      final bytes = Uint8List.fromList([
        ...'GIF89a'.codeUnits,
        0x2C, 0x01, // 寬 300
        0xC8, 0x00, // 高 200
      ]);
      expect(ImageSize.ofBytes(bytes), (width: 300, height: 200));
    });

    test('不是圖或檔案不在時是 null', () {
      expect(ImageSize.ofBytes(Uint8List.fromList([1, 2, 3])), isNull);
      expect(
        ImageSize.ofFile(
          '${Directory.systemTemp.path}/night-reader-missing-image',
        ),
        isNull,
      );
    });
  });

  group('正文裡的插圖位置', () {
    test('沒有插圖時正文與雜湊和以前一樣', () {
      final plain = ReaderContent.fromRaw(
        chapterIndex: 0,
        title: '第一章',
        rawText: '甲\n乙',
      );
      final marked = ReaderContent.fromRaw(
        chapterIndex: 0,
        title: '第一章',
        rawText: '甲\n${_m(0)}\n乙',
        illustrationSlots: const [null],
      );
      expect(marked.displayText, plain.displayText);
      expect(marked.contentHash, plain.contentHash);
      expect(marked.illustrations, isEmpty);
    });

    test('只有插圖的行不成段，圖在下一段前面；段中的圖記在字的位置', () {
      final content = ReaderContent.fromRaw(
        chapterIndex: 0,
        title: '第一章',
        rawText: '甲甲\n${_m(0)}\n乙${_m(1)}乙\n丙${_m(2)}\n${_m(3)}',
        illustrationSlots: [_slot('1'), _slot('2'), _slot('3'), _slot('4')],
      );
      expect(content.paragraphs, ['甲甲', '乙乙', '丙']);
      expect(content.displayText, '第一章\n\n甲甲\n\n乙乙\n\n丙');
      final text = content.displayText;
      expect(
        [for (final i in content.illustrations) i.offset],
        [
          text.indexOf('乙乙'), // 段前
          text.indexOf('乙乙') + 1, // 段中
          text.indexOf('丙') + 1, // 段尾
          text.length, // 章末
        ],
      );
      expect(content.illustrations.map((i) => i.src), ['1', '2', '3', '4']);
    });

    test('關掉顯示插圖時字一模一樣，只是沒有插圖', () {
      final on = ReaderContent.fromRaw(
        chapterIndex: 0,
        title: '',
        rawText: '甲\n${_m(0)}\n乙',
        illustrationSlots: [_slot('1')],
      );
      final off = ReaderContent.fromRaw(
        chapterIndex: 0,
        title: '',
        rawText: '甲\n${_m(0)}\n乙',
        illustrationSlots: const [null],
      );
      expect(on.displayText, off.displayText);
      expect(on.illustrations, hasLength(1));
      expect(off.illustrations, isEmpty);
      expect(on.contentHash, isNot(off.contentHash));
    });

    test('網路書每行前面的全形縮排不影響插圖位置', () {
      final content = ReaderContent.fromRaw(
        chapterIndex: 0,
        title: '',
        rawText: '　　甲\n　　${_m(0)}\n　　乙',
        illustrationSlots: [_slot('1')],
      );
      expect(content.paragraphs, ['甲', '乙']);
      expect(
        content.illustrations.single.offset,
        content.displayText.indexOf('乙'),
      );
    });

    test('讀不到的圖不顯示，其他照常', () {
      final content = ReaderContent.fromRaw(
        chapterIndex: 0,
        title: '',
        rawText: '${_m(0)}甲\n${_m(1)}乙',
        illustrationSlots: [null, _slot('2')],
      );
      expect(content.illustrations.map((i) => i.src), ['2']);
    });
  });

  group('切塊', () {
    Future<ChapterBlocks> blocksOf(ReaderContent content) {
      return const TextPreprocessor(useIsolate: false).process(
        ChapterText(
          id: 0,
          title: content.title,
          paragraphs: content.paragraphs,
          displayText: content.displayText,
          contentHash: content.contentHash,
          illustrations: content.illustrations,
        ),
      );
    }

    test('段前、段中、段尾、章末的插圖各自一塊，段中的圖把段落切開', () async {
      final content = ReaderContent.fromRaw(
        chapterIndex: 0,
        title: '第一章',
        rawText: '甲甲\n${_m(0)}\n乙${_m(1)}乙\n丙${_m(2)}\n${_m(3)}',
        illustrationSlots: [_slot('1'), _slot('2'), _slot('3'), _slot('4')],
      );
      final blocks = (await blocksOf(content)).blocks;
      String describe(ChapterBlock block) => block.isIllustration
          ? '圖${block.illustration!.src}'
          : '${block.text}${block.isContinuation ? '(續${block.layoutBreakBefore ? '，換行' : ''})' : ''}';
      expect(blocks.map(describe), [
        '第一章',
        '甲甲',
        '圖1',
        '乙',
        '圖2',
        '乙(續，換行)',
        '丙',
        '圖3',
        '圖4',
      ]);
      expect(
        [for (final b in blocks) b.blockIndex],
        [for (var i = 0; i < blocks.length; i += 1) i],
      );
    });

    test('位置一律落在字上，不落在插圖', () async {
      final content = ReaderContent.fromRaw(
        chapterIndex: 0,
        title: '',
        rawText: '甲\n${_m(0)}\n乙\n${_m(1)}',
        illustrationSlots: [_slot('1'), _slot('2')],
      );
      final blocks = await blocksOf(content);
      final atSecond = blocks.blockForCharOffset(
        content.displayText.indexOf('乙'),
      );
      expect(atSecond.isIllustration, isFalse);
      expect(atSecond.text, '乙');
      final atEnd = blocks.blockForCharOffset(content.displayText.length);
      expect(atEnd.isIllustration, isFalse);
    });
  });

  group('轉換正文（背景 worker）', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('illustration_transform');
      // 只有開頭的 PNG（寬 300、高 200），讀得出大小。
      final png = Uint8List(24)
        ..setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        ..setAll(16, [0, 0, 0x01, 0x2C, 0, 0, 0, 0xC8]);
      for (final src in ['a', 'b']) {
        await File(BookIllustrationStorage.pathFor(dir.path, src))
            .writeAsBytes(png);
      }
    });
    tearDown(() => dir.delete(recursive: true));

    Future<ReaderContent> transform(
      String raw, {
      String title = '第一章',
      List<ReplaceRule> rules = const [],
      bool show = true,
    }) async {
      final result = await ReaderContentTransformWorker.instance.process({
        'chapterIndex': 0,
        'bookName': '書',
        'bookOrigin': 'http://source.test',
        'chapterTitle': title,
        'rawContent': raw,
        'rulesJson': rules.map((rule) => rule.toJson()).toList(),
        'useReplaceRules': true,
        'reSegmentEnabled': false,
        'chineseConvertType': 0,
        'illustrationsDir': ?(show ? dir.path : null),
      });
      return result['document']! as ReaderContent;
    }

    test('替換規則刪掉一張圖，其他圖照樣對得上', () async {
      final content = await transform(
        '刪除<img src="a">\n保留<img src="b">後文',
        rules: [
          ReplaceRule(pattern: r'刪除[^\n]*', replacement: '', isRegex: true),
        ],
      );
      expect(content.illustrations.map((i) => i.src), ['b']);
    });

    test('章首的插圖不擋去重複章名；關掉時和沒有圖一樣', () async {
      final plain = await transform('第一章\n正文');
      final off = await transform('<img src="a">\n第一章\n正文', show: false);
      final on = await transform('<img src="a">\n第一章\n正文');
      expect(off.displayText, plain.displayText);
      expect(on.displayText, plain.displayText);
      expect(on.illustrations.single.offset, on.displayText.indexOf('正文'));
    });
  });

  group('插圖大小', () {
    ReaderIllustration illustration(int width, int height) =>
        ReaderIllustration(
          offset: 0,
          src: 's',
          path: 'p',
          pixelWidth: width,
          pixelHeight: height,
        );

    test('照原尺寸、不放大，置中', () {
      final box = IllustrationBox.layout(
        illustration(300, 60),
        contentWidth: 369,
        maxHeight: 800,
        devicePixelRatio: 3,
        gap: 10,
      );
      expect(box.rect, const Rect.fromLTWH(134.5, 10, 100, 20));
      expect(box.blockHeight, 40);
      expect(box.decodeWidth, 300);
    });

    test('比欄寬就縮到欄寬，比正文區高就縮到正文區高', () {
      final wide = IllustrationBox.layout(
        illustration(1600, 900),
        contentWidth: 320,
        maxHeight: 800,
        devicePixelRatio: 2,
        gap: 0,
      );
      expect(wide.rect.width, 320);
      expect(wide.rect.height, 180);
      final tall = IllustrationBox.layout(
        illustration(700, 2400),
        contentWidth: 369,
        maxHeight: 600,
        devicePixelRatio: 3,
        gap: 0,
      );
      expect(tall.rect.height, 600);
      expect(tall.rect.width, closeTo(175, 0.01));
    });

    testWidgets('解碼圖檔照畫出來的寬度，讀不到的檔案是 null', (tester) async {
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp(
          'illustration_decode',
        );
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/a.png');
        await file.writeAsBytes(await solidPng(120, 80));

        final images = IllustrationImages(capacity: 2);
        addTearDown(images.clear);
        final image = await images.load(file.path, 60);
        expect(image?.width, 60);
        expect(images.peek(file.path, 60), same(image));
        expect(await images.load('${dir.path}/missing.png', 60), isNull);
      });
    });

    testWidgets('讀得出大小、整張卻壞了的圖解不開；重抓到好的圖就解得開', (tester) async {
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp(
          'illustration_broken',
        );
        addTearDown(() => dir.delete(recursive: true));
        // 只有開頭的 PNG：讀得出寬高，解不開。
        final file = File('${dir.path}/broken.png');
        await file.writeAsBytes(
          Uint8List(24)
            ..setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            ..setAll(16, [0, 0, 0x01, 0x2C, 0, 0, 0, 0xC8]),
        );
        expect(ImageSize.ofFile(file.path), isNotNull);

        final images = IllustrationImages(capacity: 2);
        addTearDown(images.clear);
        expect(await images.load(file.path, 60), isNull);
        expect(await images.load(file.path, 60), isNull);
        // 清除正文後重抓，同一個路徑寫進好的圖。
        await file.writeAsBytes(await solidPng(120, 80));
        expect((await images.load(file.path, 60))?.width, 60);
      });
    });

    testWidgets('同一個路徑換了新圖：拿到新圖，不是先前解碼留著的舊圖', (tester) async {
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp(
          'illustration_replaced',
        );
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/a.png');
        await file.writeAsBytes(await solidPng(120, 80));
        final images = IllustrationImages(capacity: 2);
        addTearDown(images.clear);
        expect((await images.load(file.path, 60))?.height, 40);
        expect((await images.load(file.path, 30))?.height, 20);

        // 重抓寫回同一個路徑。兩張純色圖可能一樣大，修改時間照實際重抓
        // （隔了一段時間）往後挪。
        final before = await file.lastModified();
        await file.writeAsBytes(await solidPng(120, 60));
        await file.setLastModified(before.add(const Duration(minutes: 1)));
        expect((await images.load(file.path, 60))?.height, 30);
        // 另一個寬度先前解碼留著的也作廢了。
        expect(images.peek(file.path, 30), isNull);
        expect((await images.load(file.path, 30))?.height, 15);

        // 圖檔刪了就讀不到，不拿留著的。
        await file.delete();
        expect(await images.load(file.path, 60), isNull);
        expect(images.peek(file.path, 60), isNull);
      });
    });
  });

  group('最後一個閱讀器關掉', () {
    late Directory dir;
    late IllustrationImages images;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('illustration_release');
      images = IllustrationImages()..hold();
    });
    tearDown(() {
      images.clear();
      dir.deleteSync(recursive: true);
    });

    Future<String> picture(String name) async {
      final file = File('${dir.path}/$name.png');
      await file.writeAsBytes(await solidPng(120, 80));
      return file.path;
    }

    /// 和 App 存圖一樣，寫好另一個檔再換上。引擎讀圖時把圖檔對映進記憶體，就地
    /// 覆寫會先把檔案截短：Linux 上整個測試程序直接被系統中止，沒有錯誤訊息。
    /// Windows 在對映放開前不讓換，等一下再試。
    void swapPicture(File file, List<int> bytes, {required DateTime modified}) {
      final next = File('${file.path}.part')
        ..writeAsBytesSync(bytes)
        ..setLastModifiedSync(modified);
      for (var tries = 0; ; tries++) {
        try {
          next.renameSync(file.path);
          return;
        } on FileSystemException {
          if (!Platform.isWindows || tries == 200) rethrow;
          sleep(const Duration(milliseconds: 5));
        }
      }
    }

    /// 讀一張圖，停在 [decoding] 說的那一步：還在查圖檔，或已經開始解碼。
    /// 回傳讀圖的結果與放行查圖檔的動作。
    Future<({Future<ui.Image?> loaded, void Function() answer})> start(
      String path, {
      required bool decoding,
    }) async {
      final stat = await FileStat.stat(path);
      final answer = Completer<FileStat>();
      final loaded = IOOverrides.runZoned(
        () => images.load(path, 60),
        stat: (_) => answer.future,
      );
      if (decoding) {
        answer.complete(stat);
        // 查完就接著開始解碼；解碼在引擎的執行緒上，這幾個微任務內不會好。
        for (var i = 0; i < 5; i++) {
          await Future<void>.microtask(() {});
        }
      }
      return (
        loaded: loaded,
        answer: () {
          if (!answer.isCompleted) answer.complete(stat);
        },
      );
    }

    test('還有別的閱讀器開著時留著，都關掉才放掉', () async {
      final path = await picture('a');
      images.hold();
      final image = (await images.load(path, 60))!;
      images.release();
      expect(images.peek(path, 60), same(image));
      images.release();
      expect(images.peek(path, 60), isNull);
      expect(image.debugDisposed, isTrue);
      images.hold();
    });

    for (final decoding in [false, true]) {
      final stage = decoding ? '解碼中' : '還在查圖檔';

      test('$stage 關掉：讀完不留', () async {
        final path = await picture('a');
        final old = await start(path, decoding: decoding);
        images.release();
        old.answer();
        expect(await old.loaded, isNull);
        expect(images.peek(path, 60), isNull);
      });

      test('$stage 關掉又立刻開另一本：舊的不留，新書的圖正常', () async {
        final path = await picture('a');
        final next = await picture('b');
        final old = await start(path, decoding: decoding);
        images
          ..release()
          ..hold();
        final image = await images.load(next, 60);
        old.answer();
        expect(await old.loaded, isNull);
        expect(images.peek(path, 60), isNull);
        expect(images.peek(next, 60), same(image));
        expect(image!.debugDisposed, isFalse);
      });

      test('$stage 關掉又立刻開同一本：舊的不碰新讀的那張', () async {
        final path = await picture('a');
        final old = await start(path, decoding: decoding);
        images
          ..release()
          ..hold();
        final fresh = images.load(path, 60);
        old.answer();
        expect(await old.loaded, isNull);
        final image = await fresh;
        expect(image?.width, 60);
        expect(image!.debugDisposed, isFalse);
        expect(images.peek(path, 60), same(image));
      });
    }

    for (final closes in [false, true]) {
      test(closes ? '解碼途中圖檔換了、重讀時又關掉再開：重讀的不留' : '解碼途中圖檔換了：照新的檔再讀一次', () async {
        final path = await picture('a');
        final file = File(path);
        final before = file.statSync();
        final replacement = await solidPng(120, 60);

        // 第一次查檔馬上回、開始解碼；解完發現換過檔，再查的那次先攔著。
        var checks = 0;
        final checkedAgain = Completer<void>();
        final answer = Completer<FileStat>();
        final old = IOOverrides.runZoned(
          () => images.load(path, 60),
          stat: (_) async {
            checks++;
            if (checks == 1) return before;
            checkedAgain.complete();
            return answer.future;
          },
        );
        // 微任務之間解碼的結果進不來，換檔一定趕在解完之前。
        Future<void> microtasks() async {
          for (var i = 0; i < 10; i++) {
            await Future<void>.microtask(() {});
          }
        }

        await microtasks();
        swapPicture(
          file,
          replacement,
          modified: before.modified.add(const Duration(minutes: 1)),
        );
        final changed = file.statSync();
        final fresh = IOOverrides.runZoned(
          () => images.load(path, 60),
          stat: (_) async => changed,
        );
        await microtasks();

        await checkedAgain.future.timeout(const Duration(seconds: 10));
        var current = await fresh;
        expect(current?.height, 30);
        if (closes) {
          images
            ..release()
            ..hold();
          expect(current!.debugDisposed, isTrue);
          current = await images.load(path, 60);
        }
        answer.complete(changed);
        expect(await old, closes ? isNull : same(current));
        expect(checks, 2);
        expect(current!.debugDisposed, isFalse);
        expect(images.peek(path, 60), same(current));
      });
    }
  });
}
