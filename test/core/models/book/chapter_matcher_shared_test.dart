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
  test('共用一份索引找很多章，和每次重建索引找到的逐筆相同（繁簡字典載入前後都是）', () {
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

    expect(ChineseUtils.isInitialized, isFalse);
    compare();
    ChineseUtils.initializeFromDictionaryData(['', '', '', '風\t风\n雲\t云']);
    expect(ChineseUtils.t2s('風雲'), '风云');
    compare();
  });

  test('繁簡不同的書籤還在原本的位置時，不必轉換整份目錄；結果和逐章找最近的一樣', () {
    ChineseUtils.initializeFromDictionaryData(['', '', '', '風\t风\n雲\t云']);
    const names = ['風雲', '风云', '風 雲', '番外', '', '第3章 風', '第3章 风'];
    for (var seed = 0; seed < 200; seed++) {
      final random = Random(seed);
      final size = [0, 1, 6, 40][seed % 4];
      final toc = [
        for (var i = 0; i < size; i++)
          BookChapter(
            url: '/c/$i',
            index: i,
            title: names[random.nextInt(names.length)],
          ),
      ];
      // 檢查更新只在新出現的章裡找。
      bool among(BookChapter chapter) => seed.isEven || chapter.index % 3 != 0;
      final matcher = ChapterMatcher(toc, among: among);
      for (var item = 0; item < 40; item++) {
        final index = random.nextInt(size + 8) - 4;
        final title = names[random.nextInt(names.length)];
        final total = [0, size, size + 5][random.nextInt(3)];
        final estimated = total == 0 ? index : (index * size / total).round();
        int? nearest(bool Function(BookChapter chapter) same) {
          int? best;
          for (final (i, chapter) in toc.indexed) {
            if (!among(chapter) || !same(chapter)) continue;
            if (best == null ||
                (i - estimated).abs() < (best - estimated).abs()) {
              best = i;
            }
          }
          return best;
        }

        final expected = title.isEmpty
            ? null
            : nearest((chapter) => chapter.title == title) ??
                  nearest((chapter) => sameChapterTitle(chapter.title, title));
        if (expected == null) continue;
        expect(
          matcher.sameChapter(
            oldIndex: index,
            oldTitle: title,
            oldTotalCount: total,
          ),
          expected,
          reason: 'seed $seed, item $item',
        );
      }
    }

    // 原字索引讀一遍，原本的位置再讀一次；整份轉換會再多讀一遍。
    final chapters = [for (var i = 0; i < 60; i++) _CountedChapter(i)];
    _CountedChapter.reads = 0;
    expect(
      chapterIndexByTitle(
        chapterIndex: 30,
        chapterTitle: '第31章 风30',
        countedReversed: null,
        reversed: false,
        chapters: chapters,
      ),
      30,
    );
    expect(_CountedChapter.reads, lessThan(120));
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
      expect(marks.marks.value!.last.location.chapterIndex, 39);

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

    test('目錄面板的清單；抓正文時書源規則改了章名，下一次列就照新的', () {
      expect(
        ReaderBookmarks.chapterIndexesIn(
          bookmarks(40),
          chapters,
          reversed: false,
        ),
        List.generate(40, (i) => i),
      );
      expect(_CountedChapter.reads, size);
      _CountedChapter.reads = 0;
      expect(
        ReaderHighlights.chapterIndexesIn(
          highlights(40),
          chapters,
          reversed: false,
        ),
        List.generate(40, (i) => i),
      );
      expect(_CountedChapter.reads, size);

      final toc = [
        for (final title in ['甲', '乙', '丙']) BookChapter(title: title),
      ];
      List<int> find() => ReaderBookmarks.chapterIndexesIn(
        [Bookmark(id: 1, bookName: '書', chapterTitle: '丁')],
        toc,
        reversed: false,
      );
      expect(find(), [0]);
      toc[2].title = '丁';
      expect(find(), [2]);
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
