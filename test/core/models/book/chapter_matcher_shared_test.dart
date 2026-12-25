import 'dart:math';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/chapter_alignment.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/features/bookmark/reader_bookmarks.dart';
import 'package:night_reader/features/reader/features/highlight/reader_highlights.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

/// 數章名被讀了幾次：索引每建一次就要把整份目錄的章名讀一遍。
class _CountedChapter extends BookChapter {
  _CountedChapter(int index)
    : super(url: '/c/$index', index: index, title: '第${index + 1}章 風$index');

  static int reads = 0;

  @override
  String get title {
    reads++;
    return super.title;
  }
}

void main() {
  test('共用一份索引找很多章，和每次重建索引找到的逐筆相同；字典載入後也不沿用舊的', () {
    void compare() {
      const names = ['風雲', '风云', '番外', '正文', '上', '下'];
      String title(Random random, int index) {
        final name = names[random.nextInt(names.length)];
        return switch (random.nextInt(9)) {
          0 => '番外',
          1 => '',
          2 => '第${index + 1}章',
          3 => '${index + 1}、$name',
          4 => '第${index + 1}章 $name（求月票）',
          5 => '第${index + 1}章 $name（上）',
          6 => '第${index + 1}章 $name（下）',
          7 => name,
          _ => '第${index + 1}章 $name$index',
        };
      }

      for (var seed = 0; seed < 120; seed++) {
        final random = Random(seed);
        // 空目錄、只有一章、同名章很多與反轉的目錄都在裡面。
        final size = [0, 1, 5, 60][seed % 4];
        var toc = [
          for (var i = 0; i < size; i++)
            BookChapter(url: '/c/$i', title: title(random, i)),
        ];
        if (random.nextBool()) toc = toc.reversed.toList();
        final shared = ChapterMatcher(toc);
        for (var item = 0; item < 25; item++) {
          final index = random.nextInt(size + 8) - 3;
          final oldTitle = title(random, max(0, index));
          final total = [0, size, size + 7][random.nextInt(3)];
          expect(
            shared.align(
              oldIndex: index,
              oldTitle: oldTitle,
              oldTotalCount: total,
            ),
            alignChapter(
              oldIndex: index,
              oldTitle: oldTitle,
              oldTotalCount: total,
              newChapters: toc,
            ),
            reason: 'seed $seed, item $item',
          );
          final counted = [null, true, false][random.nextInt(3)];
          final reversed = random.nextBool();
          expect(
            shared.recordedIndex(
              chapterIndex: index,
              chapterTitle: oldTitle,
              countedReversed: counted,
              reversed: reversed,
            ),
            chapterIndexByTitle(
              chapterIndex: index,
              chapterTitle: oldTitle,
              countedReversed: counted,
              reversed: reversed,
              chapters: toc,
            ),
            reason: 'seed $seed, item $item',
          );
        }
      }
    }

    // 沒有章號、離得又遠，只能靠繁簡轉換認出來。
    final toc = [
      for (var i = 0; i < 40; i++) BookChapter(url: '/c/$i', title: '序$i'),
      BookChapter(url: '/c/40', title: '风云'),
    ];
    final kept = ChapterMatcher(toc);
    ({int index, bool matched}) find() =>
        kept.align(oldIndex: 0, oldTitle: '風雲', oldTotalCount: 0);

    expect(ChineseUtils.isInitialized, isFalse);
    compare();
    expect(find(), (index: 0, matched: false));
    ChineseUtils.initializeFromDictionaryData(['', '', '', '風\t风\n雲\t云']);
    expect(find(), (index: 40, matched: true));
    compare();
  });

  test('空目錄對不到，照原本的序號', () {
    for (final index in [-3, 0, 7]) {
      for (final total in [0, 5]) {
        expect(
          alignChapter(
            oldIndex: index,
            oldTitle: '第一章',
            oldTotalCount: total,
            newChapters: const [],
          ),
          (index: index, matched: false),
        );
      }
    }
  });

  group('書籤與標註很多時，一份目錄只建一次索引', () {
    const size = 60;
    final chapters = [for (var i = 0; i < size; i++) _CountedChapter(i)];
    List<Bookmark> bookmarks(int count) => [
      for (var i = 0; i < count; i++)
        Bookmark(
          id: i + 1,
          bookName: '書',
          chapterIndex: i,
          chapterTitle: '第${i + 1}章 風$i',
        ),
    ];
    List<Highlight> highlights(int count) => [
      for (var i = 0; i < count; i++)
        Highlight(
          id: i + 1,
          bookName: '書',
          chapterIndex: i,
          chapterTitle: '第${i + 1}章 風$i',
          quote: '字',
        ),
    ];

    setUp(() => _CountedChapter.reads = 0);

    test('閱讀器的記號與查這一句有沒有書籤', () {
      final book = Book(bookUrl: 'u', name: '書');
      final marks = ReaderBookmarks(
        book: book,
        dao: null,
        chapters: () => chapters,
      );
      final lines = ReaderHighlights(
        book: book,
        dao: null,
        chapters: () => chapters,
      );
      addTearDown(marks.dispose);
      addTearDown(lines.dispose);

      marks.value = bookmarks(40);
      expect(_CountedChapter.reads, size);
      expect(marks.marks.value.last.location.chapterIndex, 39);

      _CountedChapter.reads = 0;
      lines.value = highlights(40);
      expect(_CountedChapter.reads, size);
      expect(lines.marks.value.last.location.chapterIndex, 39);

      _CountedChapter.reads = 0;
      expect(
        marks
            .existingAt(const ReaderLocation(chapterIndex: 39, charOffset: 0))
            ?.id,
        40,
      );
      expect(_CountedChapter.reads, size);
    });

    test('換源搬書籤與標註', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final marks = BookmarkDao(db);
      final lines = HighlightDao(db);
      await marks.upsertAll(bookmarks(40));
      await lines.upsertAll(highlights(40));
      for (final move in [marks.moveToSource, lines.moveToSource]) {
        _CountedChapter.reads = 0;
        await move(
          fromName: '書',
          fromAuthor: '',
          toName: '書',
          toAuthor: '',
          oldTotalCount: size,
          fromReversed: false,
          toReversed: false,
          chapters: chapters,
        );
        // 建索引讀一遍，另外每筆寫回新章名讀一次。
        expect(_CountedChapter.reads, size + 40);
      }
    });
  });
}
