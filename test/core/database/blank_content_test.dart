import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';

/// 只有空白的正文打開來是空的，不能算已下載：算進去就不會再補抓。
void main() {
  late AppDatabase db;
  late ReaderChapterContentDao dao;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = db.readerChapterContentDao;
  });
  tearDown(() => db.close());

  const blanks = ['', ' ', '\t\n', '\u3000\u3000', '\u00A0', '\uFEFF'];

  Future<void> save(int i, String content) => dao.saveContent(
    contentKey: '$i',
    origin: 's',
    bookUrl: 'b',
    chapterUrl: 'c$i',
    chapterIndex: i,
    content: content,
    updatedAt: 1,
  );

  test('各種空白都不算已下載，有字的（前後帶空白也算）才算', () async {
    for (final (i, text) in [...blanks, ' 字 ', '字' * 5000].indexed) {
      await save(i, text);
    }
    expect(await dao.getStoredChapterUrls(origin: 's', bookUrl: 'b'), {
      'c${blanks.length}',
      'c${blanks.length + 1}',
    });
    for (var i = 0; i < blanks.length; i++) {
      expect(await dao.hasReadyContent(contentKey: '$i'), isFalse);
    }
    expect(await dao.hasReadyContent(contentKey: '${blanks.length}'), isTrue);
  });

  test('已下載清單不把長的正文讀出來，也不漏掉前後帶空白的長正文', () async {
    await save(0, '${' ' * 4000}字');
    await save(1, '字${'\n' * 4000}');
    // 比一頁還長的空白只可能是舊版留下的：清單不讀它，打開那章照樣重抓。
    await save(2, ' ' * 4000);
    expect(
      await dao.getStoredChapterUrls(origin: 's', bookUrl: 'b'),
      containsAll(['c0', 'c1']),
    );
    expect(await dao.hasReadyContent(contentKey: '2'), isFalse);
  });

  test('前後夾著全形空白或零寬字但有字、只有圖片、只有標記的都算有內容', () async {
    const texts = [
      '\u3000字\uFEFF',
      '\uFEFF\u3000字',
      '<img src="x"/>',
      '<br/>',
      '\u200B',
      '\u200D',
    ];
    for (final (i, text) in texts.indexed) {
      await save(i, text);
      expect(await dao.hasReadyContent(contentKey: '$i'), isTrue);
      expect((await dao.getEntry(contentKey: '$i'))?.isReadable, isTrue);
    }
    expect(await dao.getStoredChapterUrls(origin: 's', bookUrl: 'b'), {
      for (var i = 0; i < texts.length; i++) 'c$i',
    });
  });

  test('補抓到的正文換掉存著的空白，不換掉有字的', () async {
    Future<bool> fill(int i) => dao.fillContent(
      contentKey: '$i',
      origin: 's',
      bookUrl: 'b',
      chapterUrl: 'c$i',
      chapterIndex: i,
      content: '補抓到的',
      updatedAt: 2,
    );
    await save(0, '\u3000\n');
    await save(1, '原有的');
    expect(await fill(0), isTrue);
    expect(await fill(1), isFalse);
    expect(await dao.getContent(contentKey: '0'), '補抓到的');
    expect(await dao.getContent(contentKey: '1'), '原有的');
  });
}
