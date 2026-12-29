import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/chapter_trace.dart';
import 'package:night_reader/features/reader/book_map/read_trace.dart';
import 'package:night_reader/features/reader/book_map/reader_return_place.dart';
import 'package:night_reader/features/reader/chapter/reader_content.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

/// 看過的地方怎麼記、怎麼接到換過的正文，與原處什麼時候換（ADR 0105）。
void main() {
  setUpAll(
    () => ChineseUtils.initializeFromDictionaryData([
      for (final path in ChineseUtils.dictionaryAssetPaths)
        File(path).readAsStringSync(),
    ]),
  );

  late AppDatabase db;
  late ChapterTraceDao dao;
  late Book book;
  late List<BookChapter> chapters;
  late int revision;
  var clock = 0;

  List<BookChapter> toc(String host) => [
    for (var i = 0; i < 6; i++)
      BookChapter(
        url: 'https://$host/$i',
        title: '第 $i 章',
        bookUrl: 'https://$host/',
        index: i,
      ),
  ];

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = ChapterTraceDao(db);
    book = Book(
      bookUrl: 'https://a.test/',
      origin: 'https://a.test',
      originName: '範例',
      name: '夜航',
      author: '某人',
    );
    chapters = toc('a.test');
    revision = 1;
  });
  tearDown(() => db.close());

  ReadTrace open() => ReadTrace(
    book: book,
    dao: dao,
    chapters: () => List.of(chapters),
    chaptersRevision: () => revision,
    now: () => DateTime.fromMillisecondsSinceEpoch(++clock),
  );

  ReaderContent content(int chapter, List<String> paragraphs) =>
      ReaderContent.fromRaw(
        chapterIndex: chapter,
        title: '',
        rawText: paragraphs.join('\n'),
      );

  // 每段 8 個字，段與段隔兩個換行：第二段是 10～18。
  const lines = ['夜裡行船燈在桅上', '水聲一陣又是一陣', '書頁翻得很慢很慢'];

  test('記在正文的位置，重開還在；念過的後來自己看過就算看過', () async {
    final trace = open();
    final text = content(1, lines);
    trace.mark(text, 0, 18, heard: true);
    await pumpEventQueue();
    trace.mark(text, 0, 8);
    expect(trace.isSeen(text, 0, 8), isTrue);
    expect(trace.isSeen(text, 0, 9), isFalse);
    await trace.flush();
    trace.dispose();

    final reopened = open();
    await reopened.load();
    final row = reopened.of(1)!;
    expect(row.seen.list, [(0, 8)]);
    expect(row.heard.list, [(8, 18)]);
    expect(reopened.of(0), isNull);
    expect(reopened.hasSeen, isTrue);
    reopened.dispose();
  });

  test('正文改過：字沒變的段落接過去，對不上的留在舊的那筆不點亮', () async {
    final trace = open();
    trace.mark(content(1, lines), 0, 28);
    await pumpEventQueue();
    await trace.flush();

    final edited = content(1, ['新加的一段開場白字', lines[0], '這一段整個改寫過了', lines[2]]);
    trace.mark(edited, 0, 1);
    await pumpEventQueue();
    await trace.flush();
    final start = edited.displayText.indexOf(lines[0]);
    final last = edited.displayText.indexOf(lines[2]);
    expect(trace.of(1)!.seen.list, [
      (0, 1),
      (start, start + 8),
      (last, last + 8),
    ]);
    final rows = await dao.getByBook(book.recordName, book.author);
    expect(rows, hasLength(2), reason: '改掉的那一段還沒對上，舊紀錄要留著');

    // 換回原本的正文，全部又亮。
    trace.mark(content(1, lines), 0, 1);
    await pumpEventQueue();
    expect(trace.of(1)!.seen.list, [(0, 28)]);
    await trace.flush();
    trace.dispose();
  });

  test('換源與切換繁簡後，字一樣的章全部接過去，只留一筆', () async {
    final trace = open();
    trace.mark(content(2, lines), 0, 28);
    await pumpEventQueue();
    await trace.flush();

    chapters = toc('b.test');
    revision++;
    expect(trace.of(2), isNull, reason: '換源後只有章名相同，還不能確認是同一段');
    trace.mark(content(2, ['夜里行船灯在桅上', '水声一阵又是一阵', '书页翻得很慢很慢']), 0, 1);
    await pumpEventQueue();
    await trace.flush();
    final row = (await dao.getByBook(book.recordName, book.author)).single;
    expect(row.chapterUrl, 'https://b.test/2');
    expect(row.seen.list, [(0, 28)]);
    trace.dispose();
  });

  test('停住兩秒前改了正文，原本看過與聽過的段落仍接得回去', () async {
    final trace = open();
    final original = content(1, lines);
    trace.mark(original, 0, 8);
    trace.mark(original, 10, 18, heard: true);
    await pumpEventQueue();
    final edited = content(1, [lines[0], '整段換過了', lines[2]]);
    trace.mark(
      edited,
      edited.displayText.length - 8,
      edited.displayText.length,
    );
    await trace.flush();
    await pumpEventQueue();
    await trace.flush();
    expect(trace.of(1)!.seen.covers(0, 8), isTrue);
    expect(trace.of(1)!.heard.isEmpty, isTrue);
    final rows = await dao.getAll();
    expect(rows, hasLength(2));
    expect(rows.any((r) => r.heard.covers(10, 18)), isTrue);
    trace.dispose();
  });

  test('一滿停留時間就離開，還沒對完的段落也要存下來', () async {
    final trace = open();
    trace.mark(content(3, lines), 0, 8);
    trace.dispose();
    await pumpEventQueue();
    await trace.flush();
    final rows = await dao.getAll();
    expect(rows.single.seen.list, [(0, 8)]);
  });

  test('還沒寫入就按重刷，等候對照的段落要算上一遍', () async {
    final trace = open();
    await trace.load();
    trace.mark(content(1, lines), 0, 8);
    trace.mark(content(1, [lines.first, '另一段話']), 10, 14);
    await trace.startOver();
    await pumpEventQueue();
    await trace.flush();
    expect(trace.hasSeen, isFalse);
    expect(trace.of(1)!.before.covers(0, 8), isTrue);
    trace.dispose();
  });

  test('重刷：看過的併進以前看過，再看過的重新算', () async {
    final trace = open();
    final text = content(1, lines);
    trace.mark(text, 0, 18);
    await pumpEventQueue();
    await trace.startOver();
    expect(trace.hasSeen, isFalse);
    trace.mark(text, 0, 8);
    await trace.flush();
    final row = (await dao.getByBook(book.recordName, book.author)).single;
    expect(row.seen.list, [(0, 8)]);
    expect(row.before.list, [(0, 18)]);
    trace.dispose();
  });

  test('正文換過但新畫面還沒停滿，不能暫時把上一份的段落點亮', () async {
    final trace = open();
    trace.mark(content(1, lines), 0, 8);
    await trace.flush();
    final changed = content(1, ['換過的第一行文字', lines[1], lines[2]]);
    expect(trace.of(1, content: changed), isNull);
    trace.mark(changed, 10, 18);
    expect(trace.of(1)?.seen.covers(0, 8) ?? false, isFalse);
    await trace.flush();
    expect(trace.of(1)!.seen.list, [(10, 18)]);
    trace.dispose();
  });

  test('同章換回原文後，改寫時的紀錄不會蓋到原文', () async {
    final trace = open();
    final original = content(1, lines);
    trace.mark(original, 0, 8);
    await trace.flush();
    final changed = content(1, ['換過的第一行文字', lines[1], lines[2]]);
    trace.mark(changed, 10, 18);
    await trace.flush();
    expect(trace.of(1)!.seen.list, [(10, 18)]);
    trace.mark(original, 10, 18);
    await trace.flush();
    trace.dispose();
    final later = open();
    await later.load();
    expect(later.of(1)!.seen.list, [(0, 18)]);
    later.dispose();
  });

  test('看書途中改了書名，之後記的寫在新書名底下', () async {
    final trace = open();
    trace.mark(content(1, lines), 0, 8);
    await pumpEventQueue();
    book.name = '夜航新編';
    await trace.flush();
    expect(await dao.getByBook('夜航', '某人'), isEmpty);
    expect(await dao.getByBook(book.recordName, '某人'), hasLength(1));
    trace.dispose();
  });

  group('換過源的長篇', () {
    test('直接開始讀，整本的舊紀錄只對照一次，之後各章不再對', () async {
      const count = 3200;
      chapters = [
        for (var i = 0; i < count; i++)
          BookChapter(url: 'https://b.test/$i', title: '甲$i', index: i),
      ];
      final counted = _CountedDao(db, count);
      for (final opened in [false, true]) {
        final trace = ReadTrace(
          book: book,
          dao: counted,
          chapters: () => chapters,
          chaptersRevision: () => revision,
        );
        _CountedTrace.reads = 0;
        if (opened) {
          // 先開過地圖。
          await trace.load();
          trace.of(0);
          expect(_CountedTrace.reads, count);
          _CountedTrace.reads = 0;
        }
        final reads = <int>[];
        for (var chapter = 0; chapter < 3; chapter++) {
          trace.mark(content(chapter, lines), 0, 6);
          await trace.flush();
          expect(trace.of(chapter)?.seen.list, [(0, 6)]);
          reads.add(_CountedTrace.reads);
          _CountedTrace.reads = 0;
        }
        expect(reads, [opened ? 0 : count, 0, 0]);
        trace.dispose();
        await trace.flush();
      }
    });

    const other = ['山前看野花開滿路', '水聲一陣又是一陣', '書頁翻得很慢很慢'];
    for (final swapped in [true, false]) {
      test('對照舊段落的途中又換了目錄（${swapped ? '兩章對調' : '多一章'}），各章仍歸各章', () async {
        List<BookChapter> toc(String host, List<int> order) => [
          for (final (i, number) in order.indexed)
            BookChapter(
              url: 'https://$host/$number',
              title: '第 $number 章',
              index: i,
            ),
        ];
        chapters = toc('a.test', [0, 1]);
        final before = open()
          ..mark(content(0, lines), 0, 6)
          ..mark(content(1, other), 10, 16, heard: true);
        before.dispose();
        await before.flush();

        final slow = _SlowDao(db);
        chapters = toc('b.test', [0, 1]);
        revision++;
        final trace = ReadTrace(
          book: book,
          dao: slow,
          chapters: () => List.of(chapters),
          chaptersRevision: () => revision,
          now: () => DateTime.fromMillisecondsSinceEpoch(++clock),
        );
        await trace.load();
        expect(trace.of(0), isNull);
        trace.mark(content(0, lines), 10, 16);
        await slow.started.future;
        chapters = swapped ? toc('c.test', [1, 0]) : toc('b.test', [0, 1, 2]);
        revision++;
        expect(trace.of(0), isNull);
        final first = swapped ? 1 : 0;
        final second = 1 - first;
        trace.mark(content(second, other), 0, 6);
        slow.release.complete();
        await trace.flush();
        trace.mark(content(first, lines), 20, 26);
        await trace.flush();

        expect(trace.of(first)?.seen.list, [(0, 6), (10, 16), (20, 26)]);
        expect(trace.of(second)?.seen.list, [(0, 6)]);
        expect(trace.of(second)?.heard.list, [(10, 16)]);
        expect((await dao.getAll()).map((row) => row.chapterUrl).toSet(), {
          chapters[first].url,
          chapters[second].url,
        });
        trace.dispose();
        await trace.flush();
      });
    }

    test('同名的兩章不猜；還在對照就重刷並離開，看過的都算上一遍', () async {
      List<BookChapter> toc(String host, List<String> titles) => [
        for (final (i, title) in titles.indexed)
          BookChapter(url: 'https://$host/$i', title: title, index: i),
      ];
      chapters = toc('a.test', ['甲', '番外']);
      final before = open()
        ..mark(content(0, lines), 0, 6)
        ..mark(content(1, lines), 10, 16);
      before.dispose();
      await before.flush();

      chapters = toc('b.test', ['甲', '番外', '番外']);
      revision++;
      final slow = _SlowDao(db);
      final trace = ReadTrace(
        book: book,
        dao: slow,
        chapters: () => chapters,
        chaptersRevision: () => revision,
      )..mark(content(0, lines), 10, 16);
      await slow.started.future;
      trace.mark(content(1, lines), 0, 6);
      final over = trace.startOver();
      trace.dispose();
      slow.release.complete();
      await over;
      await trace.flush();

      final again = open();
      await again.load();
      expect(again.of(0)?.before.list, [(0, 6), (10, 16)]);
      expect(again.of(1)?.before.list, [(0, 6)]);
      expect(again.of(2), isNull);
      expect(
        (await dao.getAll()).map((row) => row.chapterUrl),
        unorderedEquals([
          'https://b.test/0',
          'https://b.test/1',
          'https://a.test/1',
        ]),
      );
      again.dispose();
      await again.flush();
    });
  });

  group('原處', () {
    ReaderReturnPlace open() => ReaderReturnPlace(
      book: book,
      dao: dao,
      chapterAt: (index) => chapters[index],
      find: ({required url, required title}) {
        final at = chapters.indexWhere((chapter) => chapter.url == url);
        return at < 0 ? null : at;
      },
    );
    ReaderLocation at(int chapter) =>
        ReaderLocation(chapterIndex: chapter, charOffset: 7);

    test('連續跳留第一個，在新的地方讀滿兩分鐘後下一次跳才換', () async {
      final place = open()..left(at(1));
      place.readFor(const Duration(seconds: 70));
      place.left(at(2));
      expect(place.location?.chapterIndex, 1);
      place.readFor(const Duration(seconds: 119));
      place.left(at(3));
      expect(place.location?.chapterIndex, 1, reason: '每次跳都重新計');
      place.readFor(const Duration(minutes: 2));
      expect(place.location?.chapterIndex, 1, reason: '沒跳之前不換');
      place.left(at(4));
      expect(place.location?.chapterIndex, 4);
      await place.flush();
      expect(
        (await dao.returnPlaceOf(book.recordName, book.author))?.chapterIndex,
        4,
      );
    });

    test('在新的地方讀了多久，關掉重開接著算', () async {
      final place = open()..left(at(1));
      place.readFor(const Duration(seconds: 90));
      await place.flush();
      final reopened = open();
      await reopened.load();
      reopened
        ..readFor(const Duration(seconds: 30))
        ..left(at(3));
      expect(reopened.location?.chapterIndex, 3);
      await reopened.flush();
    });

    test('關掉重開還在，回去之後清掉；那一章不見了就不標', () async {
      final place = open()..left(at(3));
      await place.flush();
      final reopened = open();
      await reopened.load();
      expect(reopened.location?.chapterIndex, 3);
      expect(reopened.location?.charOffset, 7);

      chapters = toc('b.test');
      expect(reopened.location, isNull);
      reopened.clear();
      await reopened.flush();
      expect(await dao.returnPlaceOf(book.recordName, book.author), isNull);
    });
  });
}

/// 數舊紀錄的章名被讀了幾次：整本對照一次，每一筆讀一次。
class _CountedTrace extends ChapterTrace {
  _CountedTrace(int index)
    : super(
        bookName: '夜航',
        bookAuthor: '某人',
        chapterUrl: 'https://a.test/$index',
        textId: 'old',
        chapterTitle: '甲$index',
        chapterIndex: index,
        textLength: 10,
        paragraphs: 'QQ==',
      );

  static int reads = 0;

  @override
  String get chapterTitle {
    reads++;
    return super.chapterTitle;
  }
}

class _CountedDao extends ChapterTraceDao {
  _CountedDao(super.db, this.count);

  final int count;

  @override
  Future<List<ChapterTrace>> getByBook(String name, String author) async => [
    for (var i = 0; i < count; i++) _CountedTrace(i),
  ];
}

/// 第一次讀舊段落時停住，等 [release]。
class _SlowDao extends ChapterTraceDao {
  _SlowDao(super.db);

  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<String> paragraphsOf(ChapterTrace trace) async {
    if (!started.isCompleted) {
      started.complete();
      await release.future;
    }
    return super.paragraphsOf(trace);
  }
}
