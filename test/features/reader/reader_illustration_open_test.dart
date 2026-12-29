import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/features/reader/text_view/illustration/illustration_images.dart';

import '../../support/app_harness.dart';

import '../../support/picture_bytes.dart';

// 整個 App 一個檔案只開一次（setUpApp）。
void main() {
  testWidgets('開著「顯示插圖」打開正文有插圖的章：圖解碼好、紙掀開；關掉再開一次也一樣', (tester) async {
    setUpPhone(tester);
    late String imagePath;
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
      const src = 'https://www.example.com/img/1.png';
      final book = (await getIt<BookDao>().getByUrl(kBookUrl))!;
      imagePath = BookIllustrationStorage.pathFor(
        await BookIllustrationStorage.dirFor(book),
        src,
      );
      await File(imagePath).create(recursive: true);
      await File(imagePath).writeAsBytes(await solidPng(1200, 800));
      // 書架上這本書停在第三章開頭：第二段後面夾一張圖。
      await ReaderChapterContentStore(
        chapterDao: getIt<ChapterDao>(),
        contentDao: getIt<ReaderChapterContentDao>(),
      ).saveRawContent(
        book: book,
        chapter: BookChapter(
          url: '${kBookUrl}c2.html',
          title: kChapterTitles[2],
          bookUrl: kBookUrl,
          index: 2,
        ),
        content: [
          kParagraphs[0],
          kParagraphs[1],
          '<img src="$src">',
          ...kParagraphs.skip(2),
        ].join('\n'),
        // 換掉書庫已經放好的這一章。
        replaceStored: true,
        saveChapterMetadata: false,
      );
    });

    // 關掉後解碼好的圖就放掉，第二次打開（換成深色）重新解碼。
    for (final (round, mode) in ['light', 'dark'].indexed) {
      await tester.runAsync(
        () => resetPrefs({
          'themeMode': mode,
          PreferKey.readerShowIllustrations: true,
        }),
      );
      await pumpApp(tester);
      await openReader(tester);
      // 欄寬 369、像素密度 3：1200 像素寬的圖縮到欄寬，照 1107 像素解碼。
      expect(
        IllustrationImages.instance.peek(imagePath, 1107),
        isNotNull,
        reason: '第 ${round + 1} 次打開',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester, const Duration(milliseconds: 300));
      expect(IllustrationImages.instance.peek(imagePath, 1107), isNull);
    }
    await tester.pump(const Duration(minutes: 1));
  });
}
