import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/storage/reader_layout_cache.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/measure/chapter_plan_disk_cache.dart';

import '../../support/text_layout.dart';

final _text = ChapterText(
  id: 0,
  title: '第一章',
  paragraphs: const ['正文'],
  displayText: '第一章\n\n正文',
  contentHash: 'content-0',
);

final _blocks = ChapterBlocks(
  chapterIndex: 0,
  title: _text.title,
  displayText: _text.displayText,
  contentHash: _text.contentHash,
  blocks: const [
    ChapterBlock(
      key: BlockKey(chapterIndex: 0, blockIndex: 0),
      text: '第一章',
      charRange: ChapterTextRange(0, 3),
      sourceParagraphIndex: -1,
      isTitle: true,
    ),
    ChapterBlock(
      key: BlockKey(chapterIndex: 0, blockIndex: 1),
      text: '正文',
      charRange: ChapterTextRange(5, 7),
      sourceParagraphIndex: 0,
    ),
  ],
);

void main() {
  late Directory base;

  setUp(() async {
    base = await Directory.systemTemp.createTemp('reader_layout_cache_');
  });

  tearDown(() => base.delete(recursive: true));

  Future<void> writePlan(
    String bookUrl,
    StyleFingerprint style,
    String build,
  ) => ChapterPlanDiskCache(
    baseDirectory: base,
    buildSignature: build,
  ).write(bookUrl: bookUrl, fingerprint: style, blocks: _blocks);

  Future<bool> hasPlan(
    String bookUrl,
    StyleFingerprint style,
    String build,
  ) async =>
      await ChapterPlanDiskCache(
        baseDirectory: base,
        buildSignature: build,
      ).read(bookUrl: bookUrl, fingerprint: style, text: _text) !=
      null;

  test('deleting a book removes its layout caches only', () async {
    await writePlan('book://a', styleOfSize(18), '1.0.0+1');
    await writePlan('book://b', styleOfSize(18), '1.0.0+1');

    await ReaderLayoutCache.deleteBook('book://a', base: base);

    expect(await hasPlan('book://a', styleOfSize(18), '1.0.0+1'), isFalse);
    expect(await hasPlan('book://b', styleOfSize(18), '1.0.0+1'), isTrue);
  });

  test(
    'the startup sweep keeps only known books and the current build',
    () async {
      await writePlan('book://kept', styleOfSize(18), '1.0.0+1');
      await writePlan('book://gone', styleOfSize(18), '1.0.0+1');
      await writePlan('book://kept', styleOfSize(18), '1.0.0+2');
      final oldMetrics = File('${base.path}/hybrid_metrics/book/style.bin')
        ..createSync(recursive: true);

      await ReaderLayoutCache.retainOnly(
        bookUrls: const ['book://kept'],
        build: '1.0.0+2',
        base: base,
      );

      expect(await hasPlan('book://kept', styleOfSize(18), '1.0.0+2'), isTrue);
      expect(await hasPlan('book://kept', styleOfSize(18), '1.0.0+1'), isFalse);
      expect(oldMetrics.parent.parent.existsSync(), isFalse);
    },
  );

  test('an old metrics folder that cannot be deleted does not stop the sweep, '
      'and goes next time', () async {
    await writePlan('book://gone', styleOfSize(18), '1.0.0+1');
    final old = File('${base.path}/hybrid_metrics/book/style.bin')
      ..createSync(recursive: true);
    Future<void> sweep() => ReaderLayoutCache.retainOnly(
      bookUrls: const [],
      build: '1.0.0+1',
      base: base,
    );

    Process.runSync('chmod', ['555', old.parent.path]);
    try {
      await sweep();
      expect(old.existsSync(), isTrue, reason: '這次真的沒刪掉');
      expect(await hasPlan('book://gone', styleOfSize(18), '1.0.0+1'), isFalse);
    } finally {
      if (old.parent.existsSync()) {
        Process.runSync('chmod', ['755', old.parent.path]);
      }
    }
    await sweep();
    expect(old.parent.parent.existsSync(), isFalse);
  }, skip: Platform.isWindows ? '用資料夾權限擋住刪除' : false);

  test('each book keeps the two most recently written styles', () async {
    for (final size in [16.0, 18.0, 20.0]) {
      await writePlan('book://a', styleOfSize(size), '1.0.0+1');
      // 檔案系統的修改時間解析度有限，隔開才分得出先後。
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    expect(await hasPlan('book://a', styleOfSize(16), '1.0.0+1'), isFalse);
    for (final size in [18.0, 20.0]) {
      expect(await hasPlan('book://a', styleOfSize(size), '1.0.0+1'), isTrue);
    }
  });
}
