import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/models/book/reader_chapter_content.dart';

/// 判斷「有沒有正文」不把正文讀出來，結果要和直接比 `content != ''` 一樣。
void main() {
  late AppDatabase db;
  late ReaderChapterContentDao dao;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = ReaderChapterContentDao(db);
  });

  tearDown(() => db.close());

  const ready = ReaderChapterContentStatus.ready;
  const failed = ReaderChapterContentStatus.failed;
  final contents = <String, ({String? content, bool stored})>{
    'null': (content: null, stored: false),
    'empty': (content: '', stored: false),
    'spaces': (content: '  \n', stored: true),
    'ideographic-space': (content: '\u3000', stored: true),
    'nul': (content: '\u0000', stored: true),
    'nul-first': (content: '\u0000正文', stored: true),
    'number': (content: '0', stored: true),
    'long': (content: '夜雨' * 20000, stored: true),
  };

  Future<void> insert(
    String url,
    String? content,
    ReaderChapterContentStatus status, {
    String origin = 'o',
    String book = 'b',
  }) => db
      .into(db.readerChapterContents)
      .insert(
        ReaderChapterContentsCompanion.insert(
          contentKey: '$origin/$book/$url',
          origin: origin,
          bookUrl: book,
          chapterUrl: url,
          chapterIndex: 0,
          content: Value(content),
          status: Value(status.code),
          updatedAt: 0,
        ),
      );

  test('NULL 與空字串不算有正文；空白、NUL 字元開頭的算；抓失敗的不算', () async {
    for (final MapEntry(key: url, value: (:content, stored: _))
        in contents.entries) {
      await insert(url, content, ready);
      await insert('failed-$url', content, failed);
    }
    // 別的書、換書源前留下的正文不算這本書的。
    await insert('other-book', '正文', ready, book: 'other');
    await insert('old-origin', '正文', ready, origin: 'old');

    final byComparison = await db
        .customSelect(
          "SELECT chapterUrl FROM reader_chapter_contents WHERE origin = 'o' "
          "AND bookUrl = 'b' AND status = ${ready.code} "
          "AND content IS NOT NULL AND content != ''",
        )
        .map((row) => row.read<String>('chapterUrl'))
        .get();
    final expected = {
      for (final MapEntry(:key, :value) in contents.entries)
        if (value.stored) key,
    };

    expect(byComparison.toSet(), expected);
    expect(await dao.getStoredChapterUrls(origin: 'o', bookUrl: 'b'), expected);
    for (final MapEntry(key: url, value: (content: _, :stored))
        in contents.entries) {
      expect(
        await dao.hasReadyContent(contentKey: 'o/b/$url'),
        stored,
        reason: url,
      );
      expect(
        await dao.hasReadyContent(contentKey: 'o/b/failed-$url'),
        isFalse,
        reason: 'failed-$url',
      );
    }
  });
}
